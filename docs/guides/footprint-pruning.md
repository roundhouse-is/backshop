---
type: Guide
title: Container Footprint & Layer Pruning Guide
description: Layer budgeting, container footprint analysis, and multi-stage pruning procedures across AMD ROCm container images.
status: stable
tags: [rocm, containers, footprint, pruning, vllm, llamacpp]
---

# Container Footprint & Layer Pruning Guide

This guide details the container footprint constraints, multi-stage layer reduction audits, and load-bearing pruning rules applied across the image catalog (`rocm-runtime`, `rocm-build`, `llamacpp`, `vllm`, and `lucebox`).

---

## 1. Layer Budget

Container registries such as GitHub Packages (GHCR) reject oversized layer blobs and time out on very large pushes and pulls. A monolithic 13.8 GB virtual-environment layer failed upload with a `blob exceeds maximum allowed size` error. The project therefore budgets each layer:

| Constraint | Budget | Effect on ROCm container builds |
|---|---|---|
| **Layer size** | **5.5 GB uncompressed** (~1.8 GB compressed) per layer | Keeps every layer well under registry blob limits and within push/pull timeouts. |
| **Layer separation** | Base OS, ROCm runtime closure, and application virtual environment in separate layers | Compressed layers beyond 3-4 GB risk socket timeouts on high-latency networks; separation also keeps each layer cacheable. |
| **Layer count** | 128 layers (OCI spec) | Typical images use 10 to 18 layers. |

The budget is this project's own ceiling, not a registry guarantee.

---

## 2. Container Footprint Summary Matrix

| Container Target | Lineage | Unpruned Size | Final Pruned Size | Net Reduction | Primary Pruning Levers | Hardware Verified |
|---|---|---|---|---|---|---|
| **`rocm-runtime`** | `fedora-minimal:45` (runtime stage, built independently) | ~2.4 GB (SDK tarball) | **0.85 GB (gfx1150) to 1.24 GB (four default targets)** | −65% to −48% | per-arch kernel data (rocBLAS, hipBLASLt, `.kpack`) scoped to `GPU_TARGETS` in the SDK unpack `RUN`; retain comgr and origami. No ELF strip. | Yes (`gfx1150`, `gfx1201`) |
| **`rocm-build`** | `fedora-minimal:45` (build stage, full SDK and toolchain) | 25.2 GB (four default targets, unscoped multiarch SDK) | **9.5 GB (gfx1150) to 12.2 GB (four default targets)** | −52% (four targets) | Per-arch kernel data scoped to `GPU_TARGETS` in the SDK unpack `RUN`; retains the Clang/LLVM toolchain, headers and tools. | Yes (Clean CMake/hipcc builds) |
| **`llamacpp`** | compiled `FROM rocm-build`, ships `FROM rocm-runtime` | ~2.5 GB | **1.18 GB** (gfx1150 serve) | −53% | Pure AOT compilation; zero host compilers, headers, or Python dependencies. | Yes (1,053 prefill / 124 decode tok/s) |
| **`vllm`** | `rocm-build` / `rocm-runtime` | 16.3 GB | **7.48 GB** | **−54.1%** | Purged CUDA packages, AITER compiler cache, CDNA kernels, and NVIDIA Triton backend. | Yes (36.0 decode tok/s on Radeon 890M) |
| **`lucebox`** | `rocm-build` / `rocm-runtime` | ~3.8 GB (upstream) | **~1.4 GB** | −63% | Source compilation for the selected targets; pruned CMake intermediate trees; host wavefront guard fix. | Yes (2.87x/3.59x decode speedup) |

---

## 3. vLLM Reduction Audit

The `vllm` image went from **16.3 GB** (unpruned) to **7.48 GB** (an **8.82 GB, −54.1%** reduction). The per-lever savings below were measured individually; they account for about 8.2 GB of the total and do not add to it exactly.

| Lever | Saving |
|---|---|
| Transitive CUDA/NVIDIA pip distributions | 3.20 GB |
| AITER `flydsl_cache` shipped in the wheel | 2.30 GB |
| AITER CDNA `.so` binaries and `aiter_meta/` on RDNA-only builds | 2.10 GB |
| Triton bundled NVIDIA backend | 369 MB |
| PyTorch test suites (`torch/test/`) | 157 MB |
| PyTorch C++ headers (`torch/include/`) | 63 MB |
| PyTorch standalone test binaries (`torch/bin/`) | 55 MB |

All of these run in the `venv-build` stage of `engines/vllm/Containerfile.rocm`, before the ELF closure is computed, so no pruned file is ever backfilled.

### Unpruned Baseline (16.3 GB)
A standard installation using `uv pip install -r backfill.txt` pulls the complete transitive dependency graph from PyPI. Several packages declare generic dependencies on CUDA, which triggers PyPI to resolve `cuda-bindings`, `cuda-toolkit[all]`, and `nvidia-*` packages. Together with bloated wheel build artifacts, the layer exceeds 13 GB, failing registry push.

### Dependency Purge
1. **CUDA Pip Purge (~3.2 GB in vLLM):**
   The backfill lock drops `nvidia-*` and `cuda-*` lines before install, so these packages are not installed. As a guard, `engines/vllm/Containerfile.rocm` also uninstalls every distribution whose name starts with `nvidia` or `cuda`:
   ```sh
   ${VENV}/bin/python -c 'import importlib.metadata as md; \
     [print(d.metadata["Name"]) for d in md.distributions() \
       if any(d.metadata["Name"].lower().startswith(p) for p in ("nvidia", "cuda"))]' \
     | xargs -r uv pip uninstall
   ```
   *Rationale:* PyTorch loads using its ROCm backend (`+rocm`). The CUDA distributions are dead weight on ROCm, and uninstalling them before ELF closure calculation keeps NVIDIA shared libraries out of the runtime image. The purged packages ship only metadata and libraries no ROCm code imports.
2. **AITER JIT Cache Purge (vLLM, ~2.3 GB):**
   The upstream AMD AITER wheel ships with a pre-populated compiler cache (`aiter/jit/flydsl_cache`):
   ```sh
   rm -rf ${VENV}/lib*/python*/site-packages/aiter/jit/flydsl_cache
   ```

### CDNA and Backend Specialization (vLLM)
1. **AITER CDNA Kernel Pruning (~2.1 GB):**
   AITER C++ and ASM kernels are disabled (`VLLM_ROCM_USE_AITER=0`) because they contain CDNA-specific instructions (`gfx908`, `gfx90a`, `gfx942`). Unless `GPU_TARGETS` includes a CDNA target, the build stage removes `aiter/jit/*.so*` (~1.8 GB) and `aiter_meta*` (~298 MB).
2. **Triton NVIDIA Backend Removal (369 MB):**
   The ROCm Triton wheel in the vLLM image includes both AMD (2.7 MB) and NVIDIA (369 MB) backends under `triton/backends/`. The NVIDIA backend is deleted and its entry point deregistered:
   ```sh
   rm -rf ${VENV}/lib*/python*/site-packages/triton/backends/nvidia
   sed -i '/nvidia = triton.backends.nvidia/d' ${VENV}/lib*/python*/site-packages/triton-*.dist-info/entry_points.txt
   ```
   *Rationale:* Prevents `triton.backends._discover_backends()` from attempting to load missing CUDA libraries.
3. **PyTorch Test Suites and Headers (157 MB and 63 MB):**
   Removes `torch/test/` and `torch/include/`. Runtime compilation in vLLM is handled by Triton, which generates C code against Python headers (`python${PYVER}-devel`) and invokes host `gcc`, requiring no LibTorch C++ headers.
4. **Standalone Test Binaries (55 MB):**
   Removes every file in `torch/bin/` except `torch_shm_manager`:
   ```sh
   find ${VENV}/lib*/python*/site-packages/torch/bin -type f ! -name torch_shm_manager -delete
   ```

---

## 4. Load-Bearing Build Invariants

### 4.1 `torch_shm_manager` Retention in `torch/bin`
PyTorch multiprocessing IPC uses a dedicated shared memory broker binary (`torch_shm_manager`). During initialization, `torch/__init__.py` invokes:
```python
_C._initExtension(_manager_path())
```
If `torch_shm_manager` is absent from `torch/bin/`, PyTorch aborts with:
```
RuntimeError: Unable to find torch_shm_manager
```
While all other test binaries in `torch/bin/` are safe to remove, `torch_shm_manager` (48 KB) is strictly load-bearing and must be preserved.

### 4.2 `rocm-comgr` is Load-Bearing
`libamd_comgr.so` (13.6 MB) is the AMD Code Object Manager. On the TheRock SDK used by these images (`10.1.0a20260822`), `libamdhip64.so` lists `libamd_comgr.so.3` in its ELF `NEEDED` entries, and HIP breaks at load without it.
- On SDK builds where comgr is loaded lazily, removing it still lets binaries link and run `--version`, but HIP device enumeration then fails on RDNA4 (`gfx1201`), silently falling back to CPU execution with 0% VRAM allocation.
- `rocm-comgr` is mandatory across all runtime containers.

### 4.3 Never Strip ROCm Shared Libraries
Several ROCm shared libraries (`librocblas.so.5`, `librocsolver.so.0`, and LibTorch `.so` files) are linked with a 64K maximum page size (`-z max-page-size=65536`).
- Standard binutils `strip` resets `PT_LOAD` segment alignments to 4K.
- When loaded, the Linux kernel ELF loader rejects the binary:
  ```
  ELF load command address/offset not page-aligned
  ```
- Stripping device binaries is forbidden in all stages.

### 4.4 Per-Arch Kernel Scoping in the SDK Unpack Layer
Overlay filesystems (OverlayFS) cannot reclaim space from underlying layers when files are deleted in a subsequent layer, so kernels must be scoped before they reach a shipped layer.
- `librocblas`, `libhipblaslt`, and their Tensile kernel libraries (`lib/rocblas/library`, `lib/hipblaslt/library`) ship in the shared `rocm-runtime` base. The kernel set is multi-gigabyte when unscoped.
- In `bases/rocm/Containerfile`, the `build` stage unpacks the SDK tarball with `tar` in a single `RUN` (bind-mounted, not `ADD`ed) and in that same `RUN` deletes the per-arch kernel data of every arch outside `GPU_TARGETS`: any path under `lib/` (except `lib/llvm`), `.kpack/` or `share/miopen/` whose name contains a gfx arch token matching none of `GPU_TARGETS` (rocBLAS, hipBLASLt and hipSPARSELt Tensile files, `.kpack` device code, MIOpen per-arch libraries and databases). Compiler, headers and tools are untouched. Both `rocm-build` and `rocm-runtime` are scoped, and the dropped bytes never reach a layer.
- The same `RUN` fails the build if any GPU target has zero rocBLAS kernel files, so `FAMILY` must cover `GPU_TARGETS`. The unshipped `prune` stage copies the already-scoped `lib/rocblas/library`, `lib/hipblaslt/library` and `.kpack`; the `runtime` stage receives them in one `COPY`.
- On TheRock 10.x, `librocblas.so` has no embedded device code and loads `/opt/rocm/.kpack/blas_lib_<arch>.kpack`. The runtime base ships it for `GPU_TARGETS`, the vLLM `closure` stage copies the remaining `.kpack` files (fft, rand, rccl, hiptensor, rocalution), and the portable tarball copies `.kpack` next to `lib/`. SDKs without `.kpack` are skipped.
- Servers add no rocBLAS or hipBLASLt kernel libraries of their own and run no later-layer prune. Never delete files in a later layer to save space.

### 4.5 `VLLM_ROCM_USE_SKINNY_GEMM=0` on RDNA
On RDNA architectures, vLLM attempts to dispatch unquantized GEMM through `_rocm_C.wvSplitK`. In nightly PyTorch 2.15 wheels, ABI symbol shifts between `_rocm_C` and LibTorch can cause runtime symbol lookup errors. Setting `VLLM_ROCM_USE_SKINNY_GEMM=0` routes unquantized GEMMs through standard `torch.nn.functional.linear`, ensuring stability without throughput loss.

---

## 5. Related Guides

- [Runtime Performance Tuning Guide](runtime-tuning.md)
- [Standalone Portable Bundle Extraction](portable-tarballs.md)
