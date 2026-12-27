---
type: Architecture
title: Inference Runtimes Architecture & Trade-offs
description: Comparative architectural analysis of llama.cpp, vLLM, and lucebox across execution models, kernel dispatch, memory footprints, and startup latency on AMD ROCm.
status: stable
tags: [architecture, runtimes, llamacpp, vllm, lucebox, trade-offs]
---

# Inference Runtimes Architecture & Trade-offs

The project supports specialized runtime containers built upon the shared ROCm SDK base lineage: `llamacpp`, `sdcpp` (`stable-diffusion.cpp`), `audiocpp` (`audio.cpp`), `vllm`, and `lucebox`. `llamacpp`, `sdcpp`, and `audiocpp` are also built for Vulkan (Mesa RADV) outside that lineage, and `loom` (`engines/loom/`) builds HRX Loom on digest-pinned Fedora bases for AMD GPUs (via bundled `libamdf`, no ROCm SDK) and Vulkan 1.3 (Mesa RADV). `infinity` (`engines/infinity/`) and `diffusers` (`engines/diffusers/`, with a layered `-video` extension) run on the torch-only `pytorch` image, and `vllm-omni` (`engines/vllm-omni/`) layers on `vllm` with `VLLM_ROCM_USE_AITER=0`. Each runtime represents a distinct operational philosophy regarding kernel dispatch, compiler residency, dependency footprint, and concurrency.

This document details the architectural mechanisms, memory characteristics, and execution trade-offs of each engine.

---

## 1. Runtime Architectures & Execution Models

### 1.1 llama.cpp (`engines/llamacpp/Containerfile.rocm`)

`llama.cpp` is a pure Ahead-Of-Time (AOT) compiled C++ inference engine optimized for deterministic latency, lightweight deployment, and quantized model execution (GGUF).

- **Execution Model**: Pure native binary (`llama-server`, `llama-cli`, `llama-quantize`, `llama-perplexity`; the `bench` variant adds `llama-bench` and `llama-batched-bench`, and the `video` variant adds `ffmpeg-free`) with zero Python runtime dependency.
- **Backends**: built for ROCm (HIP, below) by default, or for Vulkan through Mesa RADV with `BACKEND=vulkan` (`engines/llamacpp/Containerfile.vulkan`, no ROCm in the image). The Vulkan backend compiles SPIR-V shaders that the driver turns into GPU code at run time, so one image serves every RDNA generation. See [Backend Build Graph: ROCm, Vulkan and the NPU](backends.md).
- **Kernel Dispatch**: Matrix multiplications and attention operations are dispatched via the GGML HIP backend (`GGML_HIP=ON`). Kernel source code is compiled directly into GPU machine code for specified architectures (`GPU_TARGETS`) during the container build stage using `amdclang++`.
- **Compiler Residency**: No host compiler (`gcc`, `clang`) or development headers are present in the final serving image (`serve` stage). The binary links dynamically against `rocm-runtime` (`libamdhip64.so`, `libamd_comgr.so`, `rocBLAS`, `hipBLASLt`).
- **Memory Management**: Relies on memory-mapped file access (`mmap`) for instant model weight loading and direct unified memory allocation on APUs (`gfx1150`) or pinned system memory offload.

### 1.2 vLLM (`engines/vllm/Containerfile.rocm`)

`vLLM` is a high-throughput serving framework designed for multi-tenant batch serving, continuous batching, and OpenAI-compatible API orchestration.

- **Execution Model**: Python runtime coordinating asynchronous request handling, dynamic request scheduling, and PagedAttention memory management. The optional `video` variant (`make vllm/video`, `VARIANT=video`, `-video` tag) layers `ffmpeg-free` plus Python video decoders (`av` and `opencv-python-headless`) onto `vllm`.
- **Kernel Dispatch**: Hybrid AOT and JIT execution. Core PyTorch operators and C++ extensions are compiled AOT, while high-performance attention and sampling kernels are JIT-compiled on first invocation via Triton's AMD backend (`FLASH_ATTENTION_TRITON_AMD_ENABLE=TRUE`). On RDNA4 architectures (`gfx1201`), CDNA-specific AITER kernels are explicitly disabled (`VLLM_ROCM_USE_AITER=0`).
- **Wheel Provenance**: vLLM is installed from a wheel built from `GO_FORWARD_VLLM_REF` (the v0.36.0 release, plus any optional `GO_FORWARD_VLLM_PATCH`), when `VLLM_WHL` or `GO_FORWARD_VLLM_WHL` names one and `engines/vllm/vllm-check.py` accepts it for the pinned torch (2.14.0) and `GPU_TARGETS`; otherwise `make vllm` compiles the same source (`VLLM_SOURCE=auto`). `make vllm-wheel` builds the wheel, and AMD publishes no 0.36 wheel to borrow. The check loads every native extension against the target SDK and verifies device-code coverage, so an ABI mismatch is caught at build time.
- **Compiler Residency**: The serving image requires host compilation tools (`gcc`, `python-devel`) because Triton compiles C extensions against `Python.h` and generates GPU machine code on the fly during initial model inference.
- **Torch-Only Mode (`pytorch`)**: Passing `WITH_VLLM=0` (or `make pytorch`) builds the same de-vendored torch stack and Triton JIT runtime without `vllm`, `flash-attn`, or `amd-aiter`, tagged `localhost/pytorch:<rocm-tag>`. Its entrypoint runs `python` (or any given command) instead of `vllm serve`, making it a reusable base for downstream PyTorch workloads.
- **Memory Management**: PagedAttention allocates a pre-determined KV cache pool upfront based on `gpu_memory_utilization` (typically 90% of available VRAM). On integrated APUs, this pool is backed by unified system memory allocated through GTT.

### 1.3 lucebox (`engines/lucebox/Containerfile.rocm`)

Lucebox (`Luce-Org/lucebox`, server binary `luce_server`, formerly `dflash_server`) is a speculative inference server for consumer GPUs. DFlash, one of its optimizations, is a block diffusion decoding method that accelerates autoregressive model inference via draft-free speculative token prediction. It builds as the `lucebox` engine (`engines/lucebox/`).

- **Execution Model**: Native C++ server built from source, combining vendored GGML foundations with specialized HIP diffusion prefill and decode kernels.
- **Kernel Dispatch**: Employs dedicated HIP kernels compiled with wave-32 execution guarantees for RDNA architectures. Older refs include `flashprefill_kernels.hip.cu` and optional Block-Sparse-Attention (BSA) backed by `rocWMMA` sparse FlashAttention kernels (`LUCEBOX_ENABLE_BSA=ON`); newer upstream refs retired FlashPrefill/BSA.
- **Compiler Residency**: Pure AOT compiled binary. Host compilers and static build artifacts are removed during the multi-stage build.
- **Performance Characteristics**: Delivers 2.87x to 3.59x decode acceleration and a 45.7% token acceptance rate on discrete RDNA4 (`gfx1201`) hardware without the execution overhead of Python.

### 1.4 stable-diffusion.cpp (`engines/sdcpp/`)

`stable-diffusion.cpp` (`sd-server`, `sd-cli`) provides native AOT image generation and image editing for GGUF diffusion models with zero Python dependencies.

- **Backends**: `BACKEND=rocm` (default, `engines/sdcpp/Containerfile.rocm`) compiles HIP/rocBLAS/hipBLASLt device code (`SD_HIPBLAS=ON`) onto `rocm-build` and ships `sd-server` and `sd-cli` on `rocm-runtime`. `BACKEND=vulkan` (`engines/sdcpp/Containerfile.vulkan`) compiles SPIR-V shaders (`SD_VULKAN=ON`) against Koji-pinned Mesa RADV (`VK_DRIVER_FILES` locked to RADV) on `fedora-minimal:45`.
- **Socket & Headless Build**: Built with vendored WebP and WebM (`SD_WEBP=ON`, `SD_WEBM=ON`, enabling WebM output on `/sdcpp/v1/vid_gen`) and without bundled WebUI frontend (`SD_SERVER_BUILD_FRONTEND=OFF`) or OpenSSL (`SD_OPENSSL=OFF`). Supports native UNIX domain sockets when `--listen-ip` ends in `.sock`.

### 1.5 Diffusers (`engines/diffusers/`)

`rh-diffusers-serve` layers the SHA256-pinned `diffusers` wheel and FastAPI/UDS runtime onto backshop's `pytorch` image (`make pytorch`) in two stages:

- **`serve` (default):** Image generation, editing, variations, and audio pipelines (`accelerate`, `transformers`, `python-multipart`).
- **`video` (`make diffusers/video`, `-video` tag):** Extends `serve` as a separate layer with H.264 MP4 codecs (`imageio`, `imageio-ffmpeg`, PyAV) and video pipeline helpers (`einops`, `ftfy`, `scipy`, `soundfile`).

### 1.6 vLLM-Omni (`engines/vllm-omni/`)

`vllm-omni` layers the SHA256-pinned `vllm-omni` wheel onto backshop's ROCm `vllm` image (`make vllm`) for multimodal image, audio, and video serving (`/v1/videos*`). It inherits and reinforces `VLLM_ROCM_USE_AITER=0` and `VLLM_ROCM_USE_SKINNY_GEMM=0`, overrides `FLASH_ATTENTION_TRITON_AMD_ENABLE=FALSE` to avoid the `flash-attn` 2.8.3 / Triton 3.9.0 `bwd_prefill_onekernel` import crash (`get_flash_attn_version() == None`), and sets `MIOPEN_DEBUG_CONV_IMPLICIT_GEMM_ASM_FWD_GTC_XDLOPS_NHWC=0` for RDNA safety and deterministic bf16 convolutions. Its entrypoint is `vllm-omni serve --omni`.

### 1.7 audio.cpp (`engines/audiocpp/`)

`audio.cpp` (`audiocpp_server`, `audiocpp_cli`, `audiocpp_gguf`) provides native C++/ggml audio inference with zero Python runtime dependency.

- **Backends**: `BACKEND=rocm` (default, `engines/audiocpp/Containerfile.rocm`) compiles HIP/hipBLASLt device code (`ENGINE_ENABLE_HIP=ON`) on `rocm-build` and ships on `rocm-runtime`, keeping upstream's `GGML_HIP_NO_VMM=ON` default (safe across mixed dGPU and iGPU `GPU_TARGETS`) and compiling in the optional `gfx1151_v1` implementation (selected at runtime with `--backend hip --backend-impl gfx1151_v1`). `BACKEND=vulkan` (`engines/audiocpp/Containerfile.vulkan`) compiles SPIR-V shaders (`ENGINE_ENABLE_VULKAN=ON`) against Koji-pinned Mesa RADV (`VK_DRIVER_FILES` locked to RADV) on `fedora-minimal:45`.
- **Dynamic Backend Layout**: Both builds set `ENGINE_ENABLE_CPU_ALL_VARIANTS=ON` and `GGML_BACKEND_DIR=/usr/local/lib64`, installing `libggml*.so*` into `/usr/local/lib64` (registered via `/etc/ld.so.conf.d/audiocpp.conf` and `ldconfig`) so all three binaries share a single backend plugin without overriding `LD_LIBRARY_PATH` or symlinking plugins into `/usr/local/bin/`.
- **Deployment Build**: Built with `AUDIOCPP_DEPLOYMENT_BUILD=ON` (embedding `model_specs/*.json`), `AUDIOCPP_MODEL_SET=full` by default (overridable to `core` or `custom` with `AUDIOCPP_MODELS`), and `AUDIOCPP_BUILD_NATIVE_MODEL_MANAGER=OFF`. No external adapter, `python3`, `espeak-ng`, or `ffmpeg` is bundled.

---

## 2. Summary Comparison Matrix

| Architectural Dimension | `llamacpp` | `vllm` | `lucebox` |
|---|---|---|---|
| **Primary Language** | C / C++ | Python / C++ | C++ / HIP |
| **Compilation Model** | Pure AOT | Hybrid AOT / JIT | Pure AOT |
| **Runtime Host Compiler** | None (pure runtime) | `gcc` + `python-devel` | None (pure runtime) |
| **Python Environment** | None | De-vendored venv (cp314 on the go-forward line, cp313 on stable) | None |
| **Final Container Size** | 1.18 GB (gfx1150 serve) | 7.48 GB | ~1.43 GB (three targets) |
| **Cold Startup Latency** | < 1 second | 15 to 45 seconds | < 2 seconds |
| **Base Memory Overhead** | < 100 MB | ~1.5 GB to 2.5 GB | < 150 MB |
| **KV Cache Strategy** | Static ring / sliding buffer | PagedAttention pre-allocation | Internal speculative buffer |
| **Primary Target Domain** | Single-stream edge serving | Multi-user batch API | Speculative decoding acceleration |

---

## 3. Deep Architectural Trade-offs

### 3.1 Ahead-Of-Time (AOT) versus Just-In-Time (JIT) Execution

The architectural divergence between `llama.cpp` and `vLLM` reflects the trade-off between deployment simplicity and serving flexibility:

1. **AOT Runtimes (`llama.cpp`, `lucebox`)**:
   - Compiling all GPU machine code into `.hsaco` binaries during container image creation eliminates the requirement for `gcc`, `g++`, and Python headers in production.
   - Images remain compact (about 1.2 GB), pull rapidly across networks, and execute deterministically upon container launch.
   - Downside: Adding support for a new GPU architecture requires re-running the container build stage with modified `GPU_TARGETS`.

2. **JIT Runtime (`vLLM`)**:
   - Triton and PyTorch JIT compilation generates hardware-tuned kernel code dynamically based on active batch size, sequence length, and tensor dimensions.
   - Requires shipping `gcc` and `python-devel` within the runtime layer, adding approximately 350 MB of system dependencies.
   - Introduces a cold-start compilation tax on first inference requests while Triton compiles and caches kernel binaries. Persistent host cache mounts (`/root/.triton/cache`) are recommended to mitigate this latency.

### 3.2 Memory Allocation: PagedAttention versus Direct Allocation

- **PagedAttention (`vLLM`)**: Solves memory fragmentation in high-concurrency environments by breaking KV caches into non-contiguous blocks. However, vLLM pre-allocates up to 90% of available GPU VRAM upon initialization. On shared workstations or APUs where system RAM is shared with the GPU, this pre-allocation can constrain host operations unless tuned with `--gpu-memory-utilization`.
- **Direct Allocation (`llama.cpp`)**: Allocates context memory strictly according to requested context window lengths (`-c 4096`). Model weights are loaded via `mmap`, enabling multiple container processes to share physical read-only memory pages if running identical model files on the host.

### 3.3 Hardware Alignment: APUs versus Discrete GPUs

- **Integrated APUs (`gfx1150`, `gfx1151`)**: Shared unified memory eliminates PCIe bus transfer latency between CPU and GPU. `llama.cpp` leverages this directly for hybrid CPU/GPU tensor offload without driver memory copying overhead.
- **Discrete GPUs (`gfx1201`, `gfx1100`)**: Dedicated high-bandwidth GDDR6/HBM memory benefits from `vLLM` continuous batching and `lucebox` speculative decoding, maximizing compute engine saturation across high token volumes.

---

## 4. Associated Architectural Decisions

For implementation details on specific architectural components, refer to:
- [ADR 0004: De-vendored vLLM and PyTorch Lineage](../adr/0004-vllm-devendor-pipeline.md)
- [ADR 0005: From-Source Lucebox Build for RDNA4 (gfx1201)](../adr/0005-lucebox-from-source-patches.md)
- [Base Lineage Architecture](base-lineage.md)
- [Backend Build Graph: ROCm, Vulkan and the NPU](backends.md)
