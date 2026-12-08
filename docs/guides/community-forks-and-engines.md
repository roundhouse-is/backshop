---
type: Guide
title: Community Forks & Specialized Engines Guide
description: Build instructions, engine patch analysis, and deployment patterns for community forks (llama.cpp, vLLM) and specialized standalone runtimes (halogen-server).
status: stable
tags: [guide, llamacpp, vllm, halogen, forks, strix-halo, rdna4, mmq]
---

# Community Forks & Specialized Engines Guide

This guide details how to build and deploy specialized community forks of **llama.cpp** and **vLLM** on the shared ROCm base lineage, analyzes hardware-specific kernel patches (such as Strix Halo MMQ prefill tuning), and provides deployment patterns for purpose-built standalone runtimes like **halogen-server**.

---

## 1. Architectural Motivation

Both AMD Strix Halo (`gfx1151`, RDNA3.5 unified-memory APU with a 256-bit memory bus) and Radeon AI PRO R9700 (`gfx1201`, RDNA4 discrete GPU) utilize Wave32 execution models. Upstream inference runtimes often lag behind these microarchitectures, exhibiting:

- High Vector General Purpose Register (VGPR) pressure that leads to register spilling.
- Local Data Share (LDS) workgroup limits in custom attention and sampling kernels.
- CDNA-only hardware kernel assumptions (e.g. AITER ASM kernels).
- Suboptimal default matrix multiplication tile sizes for prompt prefill.

To solve this without abandoning container standards and layer caching, the project provides parameterized build interfaces to compile custom forks directly against the relocatable ROCm SDK base.

---

## 2. Building Custom llama.cpp Forks

Upstream `llama.cpp` (`ggml-org/llama.cpp`) provides broad cross-vendor compatibility but omits architecture-specific kernel retiling for newer RDNA targets.

### Popular Community Forks

| Fork Repository | Target Architecture | Primary Enhancements |
|---|---|---|
| [**charlie12345/ROCmFPX**](https://github.com/charlie12345/ROCmFPX) | Strix Halo (`gfx1151`), R9700 (`gfx1201`), RDNA3/3.5 | Native AMD-first low-bit weight quantization (ROCmFP4, ROCmFP4_FAST, ROCmFP2, ROCmI4), MTP self-speculative decoding, and agent tensor routing. |
| [**halo-box/strix-llama.cpp**](https://github.com/halo-box/strix-llama.cpp) | Strix Halo (`gfx1151`) | Patched MMQ prefill kernels, Flash-Attention stabilization on RDNA3.5, unified-memory allocation tuning. |
| [**stew675/llama-cpp-rdna-boosts**](https://github.com/stew675/llama-cpp-rdna-boosts) | R9700 (`gfx1201`) & RDNA3/3.5 | Adaptive Multi-Token Prediction (MTP), Wave32 GEMM kernel tuning, fast dequantization pathways. |
| [**Nathanw1014/strix-halo-llamacpp**](https://github.com/Nathanw1014/strix-halo-llamacpp) | Strix Halo (`gfx1151`) | MoE prompt-processing speedups and Flash-Attention configurations. |

### Build Syntax

Forks can be built declaratively using pre-configured recipes (`make recipe/<name>`) or configured manually via `make llamacpp`:

```bash
# Build using declarative recipes
make recipe/halobox
make recipe/rocmfpx

# Or build manually with repository and ref knobs
make llamacpp \
  GPU_TARGETS=gfx1151 \
  LLAMACPP_REPO=halo-box/strix-llama.cpp \
  REF=main

# Build stew675 fork for R9700 (gfx1201)
make llamacpp \
  GPU_TARGETS=gfx1201 \
  LLAMACPP_REPO=stew675/llama-cpp-rdna-boosts \
  REF=main
```

`LLAMACPP_REPO` accepts GitHub `owner/repo` shorthand or any git URL on any host (https or `git@`). The resulting image tag tracks the `owner/repo` path and the ref:
`localhost/llamacpp:rocm<ver>-<arch>-<fork-owner>-<fork-repo>-<ref>`.

### ROCmFPX (Low-Bit FP4/FP2 Quantization & Agent Presets)

`charlie12345/ROCmFPX` is a specialized fork engineered for extreme memory bandwidth savings on AMD hardware. It introduces AMD-tailored low-bit formats that run on native HIP MMQ pathways:

- **ROCmFP4 (4.5 bpw):** Dual E2M1 FP4 encoding with per-group scales, maximizing quality for high-parameter models.
- **ROCmFP4_FAST (4.25 bpw):** Optimized FP4 format tuned for faster dequantization and higher decode throughput.
- **ROCmFP2 (2.5 bpw):** Ultra-low bitwidth format enabling large models to fit into constrained VRAM or unified memory.
- **ROCmI4 (4.0 bpw):** Native IU4 format optimized for WMMA on Strix Halo (`gfx1151`).

#### Building ROCmFPX

`make rocmfpx` is an alias for `make recipe/rocmfpx`. The recipe configures `-DGGML_HIP_FORCE_MMQ=ON` (required for ROCmFPX's low-bit kernel dispatches) and targets `main`:

```bash
# Build ROCmFPX for the recipe's default GPU targets (gfx1100, gfx1150, gfx1151, gfx1201)
make rocmfpx

# Build ROCmFPX specifically for Strix Halo (gfx1151)
make rocmfpx GPU_TARGETS=gfx1151 REF=main
```

#### Quantize and Serve Workflow

Because ROCmFPX formats are non-standard GGUF types, `engines/llamacpp/Containerfile.rocm` packages `llama-quantize` directly inside the production `serve` stage. Models can be quantized and served in the same environment:

```bash
# 1. Convert an existing BF16 or NVFP4 GGUF model to ROCmFP4
podman run --rm -v /path/to/models:/models:z \
  localhost/llamacpp:rocm10.1.0a20260822-gfx1151-charlie12345-ROCmFPX-main \
  llama-quantize /models/Qwen2.5-32B-Instruct-BF16.gguf /models/Qwen2.5-32B-ROCmFP4.gguf ROCmFP4

# 2. Serve the quantized model
podman run --rm -it \
  --device /dev/kfd --device /dev/dri \
  --security-opt seccomp=unconfined --group-add keep-groups --ipc host \
  -v /path/to/models:/models:ro \
  -p 8080:8080 \
  localhost/llamacpp:rocm10.1.0a20260822-gfx1151-charlie12345-ROCmFPX-main \
  llama-server \
  -m /models/Qwen2.5-32B-ROCmFP4.gguf \
  --host 0.0.0.0 --port 8080 -ngl 99 -fa
```

---

## 3. Engine Patch Analysis: Strix Halo MMQ Prefill Tuning

A frequent question is whether **Strix Halo MMQ Prefill Tuning** is a build argument or an engine patch.

### Verdict: It is an Engine Patch

In `llama.cpp`, MMQ (Matrix Multiplication for Quantized tensors) executes matrix multiplication directly against quantized weights without dequantizing them into FP16 or FP32 first.

In upstream stock `llama.cpp`, the MMQ HIP kernel definitions in `ggml-cuda/mmq.cu` (or `ggml-hip/mmq.cu`) hardcode block tiling shapes and warp allocations designed for CDNA or older RDNA architectures:

1. **VGPR Register Pressure:** On `gfx1151`, the upstream default tile dimensions allocate more vector registers than the physical hardware register file can accommodate per SIMD unit.
2. **Register Spilling:** This register overflow forces the compiler to spill VGPRs to scratch memory (local memory or system RAM), dropping compute occupancy to a fraction of hardware capacity during the prompt processing (prefill) phase.
3. **Kernel Retiling Patch:** The `halo-box/strix-llama.cpp` and `stew675/llama-cpp-rdna-boosts` forks modify the internal C++/HIP template parameters inside `mmq.cu`:
   - `mmq_x = 48`
   - `mmq_y = 64`
   - `nwarps = 4`
4. **Why It Cannot Be an ENV or CMake Flag:** Upstream `llama.cpp` does not expose runtime environment variables or CMake definition toggles for MMQ kernel warp dimensions. These templates are resolved at C++ compile time. Unlocking this prefill speedup requires compiling a fork with the kernel patch applied.

---

## 4. Building Custom vLLM Forks from Source

`engines/vllm/Containerfile.rocm` supports from-source wheel compilation within the `wheel-src` multi-stage build lane, fully isolated from runtime dependencies.

### Notable vLLM Forks and Branches

| Fork / Source | Target Architecture | Focus Area |
|---|---|---|
| [**magiccodingman/vllm-radiance**](https://github.com/magiccodingman/vllm-radiance) | R9700 (`gfx1201`) | Native FP8 WMMA kernel execution without FP32 dequantization fallbacks. |
| **kyuz0 patches** | Strix Halo (`gfx1151`) | LDS thread capping in `vllm/csrc/sampler.cu` (512 vs 1024 threads), W4A16 GEMM support. |
| **vllm-project/vllm PR branches** | Multi-arch | Testing in-flight ROCm pull requests before upstream merges. |

### Build Syntax

Custom vLLM forks can be built using recipes (`make recipe/<name>`) or manual build knobs:

```bash
# Build using declarative recipe
make recipe/vllm-radiance

# Or build manually with repository and ref knobs
make vllm \
  GPU_TARGETS=gfx1201 \
  VLLM_REPO=magiccodingman/vllm-radiance \
  VLLM_REF=main

# Build custom vLLM branch for Strix Halo (gfx1151)
make vllm \
  GPU_TARGETS=gfx1151 \
  VLLM_REPO=vllm-project/vllm \
  VLLM_REF=my-rocm-fix-branch
```

`VLLM_REPO` accepts `owner/repo` shorthand or any git URL. When `VLLM_REF` or a non-default `VLLM_REPO` is specified, the Makefile automatically:
1. Directs the build to the `wheel-src` compilation stage.
2. Clones the requested repository and checks out the specific tag, branch, or commit SHA.
3. Compiles the custom vLLM C++/HIP extensions against the de-vendored PyTorch and ROCm toolchain.
4. Drops the resulting wheel into the relocatable venv and tags the output image with the repository and ref identity (`localhost/vllm:rocm<ver>-<arch>-<fork-owner>-<fork-repo>-<ref>`). The source-fetch layer reruns only when the ref has moved.

---

## 5. Specialized Standalone Engines: halogen-server

[**peonist-ai/halogen-server**](https://github.com/peonist-ai/halogen-server) represents an alternative paradigm: a purpose-built, highly specialized inference engine tuned exclusively for **Qwen3.8 27B** on **AMD Strix Halo (`gfx1151`)**.

### Architectural Differences

Unlike general-purpose runtimes (`llama.cpp`, `vLLM`), `halogen-server`:
- Targets exactly one GPU microarchitecture (`gfx1151`) and hard-rejects discrete cards.
- Utilizes custom `.hgn` checkpoint format mapped directly into unified system memory.
- Bakes W4A4 quantized execution for enhanced prompt prefill throughput.
- Enforces speculative decoding by default for single-user generation.

### Deployment with Podman / Compose

`halogen-server` is distributed as a pre-built binary container (`ghcr.io/peonist-ai/halogen:0.1.4`) that operates in either a monolithic or two-container split topology:

```yaml
services:
  engine:
    image: ghcr.io/peonist-ai/halogen:0.1.4
    command: ["engine"]
    environment:
      HALOGEN_BIND: 0.0.0.0
      HALOGEN_PORT: "8730"
      HALOGEN_CHECKPOINT: /models/qwen3.8-27b-p1w4d-d2.hgn
      HALOGEN_DRAFTER: "2"
    volumes:
      - /path/to/models:/models:ro
    devices: ["/dev/kfd", "/dev/dri"]
    group_add: ["keep-groups"]
    security_opt: ["seccomp:unconfined"]
    ipc: host
    ulimits:
      memlock: -1
    restart: unless-stopped

  api:
    image: ghcr.io/peonist-ai/halogen:0.1.4
    command: ["api"]
    depends_on: [engine]
    environment:
      HALOGEN_ENGINE: engine:8730
      HALOGEN_API_PORT: "8731"
      HALOGEN_TOKENIZER: /tokenizer
    ports:
      - "8731:8731"
    volumes:
      - /path/to/tokenizer:/tokenizer:ro
    restart: unless-stopped
```

### Memory Budgeting Rules on 128 GB Unified APUs

The KV cache memory pool for halogen scales strictly by the product of slots and context length:
$$\text{Pool Size} = \text{KV\_SLOTS} \times \text{SLOT\_CTX} \times 64\text{ KiB}$$

| `HALOGEN_KV_SLOTS` | `SLOT_CTX` | Total KV Pool | Concurrency Mode |
|---|---|---|---|
| **1 (Default)** | 262,144 | 17.2 GB | Speculative decoding enabled (~31 tok/s) |
| **2** | 131,072 | 17.2 GB | Batched concurrent serving (speculation disabled) |
| **4** | 65,536 | 17.2 GB | Batched concurrent serving (speculation disabled) |
| **8** | 32,768 | 17.2 GB | Batched concurrent serving (speculation disabled) |
| **8** | 262,144 | **137 GB** | **Fails: Exceeds physical 128 GB memory** |

---

## 6. Summary Comparison

| Criterion | This project (`llamacpp`) | This project (`vllm`) | `peonist-ai/halogen-server` |
|---|---|---|---|
| **Supported Hardware** | `gfx1100`, `gfx1150`, `gfx1151`, `gfx1201`, CDNA | `gfx1100`, `gfx1150`, `gfx1151`, `gfx1201` | `gfx1151` only |
| **Fork Flexibility** | Any repo/branch via `LLAMACPP_REPO` | Any repo/branch via `VLLM_REPO` | Closed engine, pre-built binary image |
| **Model Formats** | GGUF | HuggingFace Safetensors, AWQ, GPTQ | Proprietary `.hgn` checkpoint format |
| **Layer Caching** | Shared relocatable ROCm SDK base | Shared relocatable ROCm SDK base | Standalone binary image |
| **Primary Use-Case** | General local LLM serving and testing | Scalable production batch serving | Dedicated peak-performance Qwen3.8-27B serving on Strix Halo |
