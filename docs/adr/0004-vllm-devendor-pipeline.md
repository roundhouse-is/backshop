---
type: Decision
title: "ADR 0004: De-vendored vLLM and PyTorch Lineage"
description: Architectural pipeline to decouple vLLM and PyTorch from upstream bundled ROCm wheels, binding directly to the shared ROCm SDK base to reduce container footprint by 54%.
status: stable
tags: [adr, vllm, pytorch, devendor, wheels, closure, footprint]
---

# ADR 0004: De-vendored vLLM and PyTorch Lineage

## Context

Upstream AMD wheels for PyTorch and vLLM are designed to be self-contained on generic Linux hosts. To achieve this, AMD wheels declare dependencies on meta-packages such as `rocm[libraries]` or `_rocm_sdk_core`.

These dependency packages vendor duplicate copies of the ROCm SDK libraries (including `libamdhip64`, `librocblas`, `libhipblaslt`, and `MIOpen`) directly inside the Python virtual environment under `site-packages/_rocm_sdk_core/lib/`. When combined with transitive dependencies pulled in by standard package resolvers (such as NVIDIA CUDA runtime packages), a typical vLLM container image expands to over 16 GB, far over this project's per-layer budget (5.5 GB uncompressed, ~1.8 GB compressed) and resulting in significant layer duplication against the base OS image.

## Decision

Decouple the PyTorch and vLLM virtual environments from bundled ROCm meta-packages. Install upstream ROCm wheels using `--no-deps` through `engines/vllm/torch-stack.sh` (the single installer for `engines/vllm/Containerfile.rocm`), bind them to the shared base lineage (`rocm-runtime`), and execute a five-step de-vendoring pipeline during image construction:
1. Neuter the internal PyTorch bootstrap hook (`torch/_rocm_init.py`).
2. Compute a recursive ELF-NEEDED dynamic library closure (`engines/vllm/rocm-elf-closure.sh`) from the venv against the full SDK.
3. Rely on `rocm-runtime` for arch-scoped hipBLASLt Tensile kernel data (`.dat` and `.hsaco`) and assert its presence at build time.
4. Inject `amdsmi` bindings and enforce pre-initialization ordering via `sitecustomize.py`.
5. Reassert de-vendored ROCm wheels after PyPI dependency resolution to prevent resolver overwrites.

Two further decisions govern the wheels themselves: only torch, torchvision and torchaudio are pinned, with triton and the device wheels resolved from torch's metadata (step 6), and vLLM is installed from a prebuilt wheel only when `engines/vllm/vllm-check.py` accepts it for the pinned torch and `GPU_TARGETS`, otherwise it is compiled from the pinned release (`v0.34.0` plus `68917-decisions-predicate.diff`) (step 7).

## Status

Accepted. Enforced in `engines/vllm/Containerfile.rocm`.

## Rationale & The Pipeline Steps

### 1. Neutering `torch/_rocm_init.py`
Upstream AMD PyTorch wheels include a module initialization script (`torch/_rocm_init.py`) that executes:
```python
import rocm_sdk
rocm_sdk.initialize_process(...)
```
Because the `_rocm_sdk_core` package is excluded, this import fails with `ModuleNotFoundError`. By deleting `torch/_rocm_init.py` from the virtual environment during the build stage, PyTorch falls back to its guarded `except ImportError: pass` code path. Dynamic library resolution then proceeds through standard `LD_LIBRARY_PATH` configuration (`/opt/rocm/lib`).

### 2. Recursive ELF Closure Backfill
Unlike `llama.cpp`, which requires only basic HIP runtime and BLAS libraries, PyTorch and vLLM depend on an extensive matrix of acceleration libraries (MIOpen, RCCL, hiprtc, hipfft, hiprand, hipsparse, hipsolver, hipsparselt, rocm-openblas).
Rather than shipping the entire 18 GB SDK, the `closure` build stage performs a recursive Breadth-First Search (BFS) on all `DT_NEEDED` ELF headers of `.so` files found in the virtual environment. It copies only the dynamically resolved libraries into an `/extra/lib` directory, which is layered into the final runtime image.

### 3. hipBLASLt Tensile Kernel Data Inclusion
Matrix multiplication operations in vLLM rely on `hipBLASLt`. Unlike dynamic libraries, Tensile kernel implementations (`.dat` metadata tables and `.hsaco` code objects) are stored as data files in `/opt/rocm/lib/hipblaslt/library/<arch>/`.
Because data files are not declared in ELF `DT_NEEDED` tags, dynamic linker scans fail to detect them. Without these files, runtime GEMM operations crash with `HIPBLAS_STATUS_INVALID_VALUE`. Arch-scoped `lib/hipblaslt/library` is shipped in the shared `rocm-runtime` base (`bases/rocm/Containerfile` `prune` stage, 205 MB total across the four default targets on TheRock `10.1.0a20260822`), and the `runtime` stage of `engines/vllm/Containerfile.rocm` asserts that `${ROCM_PATH}/lib/hipblaslt/library` is present and non-empty.

### 4. amdsmi Injection & Initialization Ordering
vLLM performs an initial hardware probe using AMD SMI:
```python
import amdsmi
amdsmi.amdsmi_init()
handles = amdsmi.amdsmi_get_processor_handles()
```
If Python imports `torch` and initializes the HIP runtime before `amdsmi_init()` executes, the driver interface enters a deadlock state where `amdsmi` discovers zero processor handles.
To resolve this, the container injects `amdsmi` Python bindings and creates a `sitecustomize.py` script in the virtual environment. This script runs automatically on Python interpreter startup before any application imports occur:
```python
try:
    import os
    if os.path.exists("/dev/kfd"):
        import amdsmi
        amdsmi.amdsmi_init()
except Exception:
    pass
```

### 5. Resolver De-vendor Reassertion
When secondary Python dependencies (such as `ray`, `transformers`, or `huggingface-hub`) are installed with dependency resolution enabled (`uv pip install -r backfill.txt`), standard PyPI index resolvers inspect package metadata declaring generic `torch` dependencies. The resolver attempts to replace the installed ROCm wheels with generic PyPI CUDA or CPU wheels.
The build pipeline protects against this by executing a two-pass strategy:
1. Generate a filtered requirement manifest that excludes ROCm core wheels (`SKIP` set), resolve it in isolation with `uv pip compile` and a public torch override (`torch==<pinned version without the local suffix>`), drop the torch, triton, CUDA and ROCm lines, and install the rest `--no-deps`. Resolving in place around the installed ROCm torch backtracks other packages to ancient releases (measured: `datasets 1.2.1` with `tqdm 4.49`, which crashes `vllm serve`).
2. Immediately following the backfill install, re-run `uv pip install --no-deps --reinstall` on the ROCm wheels (`torch`, `torchvision`, `torchaudio`, `triton`, `flash-attn`, `vllm`, `amd-aiter`, and the device wheels, installed last). `WITH_VLLM=0` images follow the same backfill and reassertion.
3. Assert via `grep` that `torch` retains its `+rocm` build identifier in `pip freeze`, and that no `_rocm_sdk_core` is present, before stage completion.

### 6. Metadata-Resolved Torch Companions
Only `torch`, `torchvision` and `torchaudio` are pinned in `versions.mk`. `scripts/torch-stack.sh` resolves `triton` and the device wheels from torch's own metadata with `uv pip compile`, drops the bundled ROCm packages (`rocm`, `rocm-sdk-*`), and installs with `--no-deps`. On the go-forward line the Makefile passes `TORCH_DEVICE_EXTRAS=device-<arch>,...` for every GPU target; each extra pulls the per-arch device wheel and its family wheel (`amd-torch-device-gfx110x`, `gfx115x`, `gfx12-0`). `flash-attn` is one pinned pure-Python wheel (`FLASH_ATTN_WHL`, the Triton AMD build) shared by both lines.

### 7. Prebuilt-or-Compile vLLM
vLLM v0.34.0 requires `torch==2.14.0` at build time, and AMD publishes no 0.34 wheel (each wheel's native extensions load against exactly one torch series). `make vllm-wheel` compiles `GO_FORWARD_VLLM_REF` (`v0.34.0`) with `GO_FORWARD_VLLM_PATCH` (`68917-decisions-predicate.diff`) into `dist/` in the `wheel-src` stage, and `GO_FORWARD_VLLM_WHL` or a caller's `VLLM_WHL` names a hosted copy.

The `closure` stage runs `engines/vllm/vllm-check.py` after importing torch on the target SDK. Every native extension of vllm, flash_attn and aiter must load with `RTLD_NOW`, and every extension carrying HIP device code must include each `GPU_TARGETS` entry. No GPU is needed. `make vllm` (`VLLM_SOURCE=auto`) builds `--target closure` with the supplied prebuilt candidate first; on success it builds the `vllm` stage from the wheel, otherwise it compiles `GO_FORWARD_VLLM_REF` + `GO_FORWARD_VLLM_PATCH` against the pinned torch in `wheel-src`. `VLLM_SOURCE=prebuilt|source` forces one path. `make vllm-candidates` searches for the newest passing wheel and torch pair and prints `versions/amd.mk` pins.

## Consequences

### Positive
- Container image size drops from 16.3 GB raw down to 7.48 GB uncompressed (a 54.1% reduction).
- Eliminates duplicate runtime libraries between the OS layer and Python virtual environment.
- Complies with the per-layer budget (<5.5 GB uncompressed per layer).

### Negative
- Requires maintaining explicit wheel URLs in `versions.mk`, the single place that holds them, across ROCm releases. The Containerfiles carry no pin defaults and are built through `make`.
- Requires the torch device wheels of every targeted GPU (`TORCH_DEVICE_EXTRAS`, generated from `GPU_TARGETS`).
- The torch pin follows the prebuilt vLLM wheel, so the two are bumped together. A candidate that fails the check costs a source build of vLLM.
- Increases multi-stage container build complexity.

## References
- [Inference Runtimes Architecture & Trade-offs](../architecture/inference-runtimes.md)
- [Container Footprint & Layer Pruning Guide](../guides/footprint-pruning.md)
- [ADR 0003: Absolute Prohibition of Stripping ROCm Shared Libraries](0003-forbid-elf-stripping-64k-pages.md)
