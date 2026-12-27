---
type: Guide
title: Runtime Performance Tuning Guide
description: Operator knobs, hardware profiles, runtime configuration levers, and known upstream runtime limits for vLLM, llama.cpp (ROCm and Vulkan), ROCm and Mesa RADV deployments.
status: stable
tags: [tuning, performance, vllm, llamacpp, rocm, vulkan, radv, apu]
---

# Runtime Performance Tuning Guide

This guide outlines performance tuning knobs, runtime levers, and environment configurations for operating **vLLM**, **llama.cpp**, and **lucebox** on AMD RDNA3, RDNA3.5, and RDNA4 hardware, on ROCm and, for llama.cpp, on Vulkan (Mesa RADV).

These optimizations represent operator-facing runtime options rather than static image defaults, enabling deployment configurations tailored to specific workloads, memory budgets, and silicon profiles (integrated APU versus discrete GPU).

---

## 1. Hardware Profile Matrix

| Setting / Lever | Integrated APU (`gfx1150`, `gfx1151`) | Discrete RDNA (`gfx1201`, `gfx1100`) | Operational Rationale |
|---|---|---|---|
| **`HSA_ENABLE_SDMA`** | `0` if timeouts or hangs occur (compute blit kernels) | `1` (default, hardware DMA) | A tuning knob, not baked into any image. APU hardware SDMA can cause IOMMU timeouts or driver hangs during large weight copies; discrete cards utilize full PCIe bandwidth. |
| **vLLM Graph Execution** | Default HIPGraphs (or `--enforce-eager` if VRAM < 16 GB) | Default HIPGraphs | HIPGraphs eliminate CPU dispatch overhead during continuous batch decoding (~45s warmup, 0.50 GiB VRAM buffer). |
| **vLLM KV Cache** | `--kv-cache-dtype fp8` | `--kv-cache-dtype fp8` | Doubles token capacity and request concurrency with native hardware FP8 on RDNA3, RDNA3.5, and RDNA4. |
| **vLLM Persistent Cache** | `-v /host/cache:/root/.triton/cache:z` | `-v /host/cache:/root/.triton/cache:z` | Reduces engine startup delay from ~30s to ~9.37s (>3.2x faster). |
| **`llama.cpp` Flash Attention** | `-fa` / `LLAMA_ARG_FLASH_ATTN=on` | `-fa` / `LLAMA_ARG_FLASH_ATTN=on` | Reduces memory by 30-50% and accelerates prefill on context lengths exceeding 2,048 tokens. |
| **`llama.cpp` KV Cache** | `-ctk q8_0 -ctv q8_0` | Default (`f16`) or `q8_0` | Halves memory bus traffic on unified LPDDR5x memory architectures. |
| **Memory Allocation** | `PYTORCH_HIP_ALLOC_CONF=expandable_segments:True` | `PYTORCH_HIP_ALLOC_CONF=expandable_segments:True` | Prevents virtual memory fragmentation in PyTorch allocations. |

---

## 2. vLLM Runtime Tuning Levers

### 2.1 HIPGraph Execution versus `--enforce-eager`

In continuous batch serving, standard PyTorch eager execution dispatches every operation through Python and the HIP runtime, creating a CPU dispatch bottleneck during token decoding. vLLM captures CUDA/HIP graphs across predefined batch shapes to replay model execution as single GPU operations.

- **Default Graph Mode (Recommended for Production):**
  - Use for production serving, multi-client continuous batching, and latency-sensitive deployments.
  - On the Radeon 890M (`gfx1150`), capturing 35 graph batch shapes requires approximately **45 seconds** at startup and allocates a **0.50 GiB** VRAM buffer.
- **When to Use `--enforce-eager`:**
  - When GPU memory is constrained (for example, fitting an 8B parameter model into a 16 GB unified APU pool) and the 0.50 GiB graph buffer triggers out-of-memory errors.
  - When debugging kernel faults, isolating numerical instability, or profiling individual operator overheads.

```sh
# Production invocation with default HIPGraphs
vllm serve Qwen/Qwen2.5-7B-Instruct --gpu-memory-utilization 0.90

# Memory-constrained invocation disabling graph capture
vllm serve Qwen/Qwen2.5-7B-Instruct --enforce-eager
```

### 2.2 FP8 KV Cache Quantization (`--kv-cache-dtype fp8`)

RDNA3 (`gfx1100`), RDNA3.5 (`gfx1150`, `gfx1151`), and RDNA4 (`gfx1201`) provide hardware support for FP8 (`fp8_e4m3` and `fp8_e5m2`) operations.

- **Usage:**
  ```sh
  vllm serve <model> --kv-cache-dtype fp8
  ```
- **Empirical Benchmarks (Radeon 890M, 64 GB host RAM, `Qwen3-0.6B`):**
  - **FP16 KV Cache (Default):** 158,704 tokens capacity (77.5x max concurrency for 2K context).
  - **FP8 KV Cache:** **317,488 tokens** capacity (**155.0x max concurrency** for 2K context).
  - **Throughput:** Maintained identical ~24.8 to 36.0 tok/s decoding speed while doubling available token concurrency.

### 2.3 Persistent Triton Kernel Cache

vLLM dynamically compiles AMD Triton kernels (attention, RMSNorm, sampling) on first use. Without a persistent cache volume, kernels are recompiled whenever the container restarts.

- **Usage:**
  Mount a persistent host directory at `/root/.triton/cache` (automated via `make vllm/run`; no `:z`, because the run passes `--security-opt label=disable`):
  ```sh
  podman run --rm -v /var/cache/triton:/root/.triton/cache ...
  ```
- **Empirical Startup Latency Metrics:**
  - **Cold Engine Initialization:** 30.22 seconds (compiling HSACO binaries from scratch).
  - **Warm Engine Initialization:** **9.37 seconds** (**>3.2x faster startup**).
  - **Disk Overhead:** ~26 MB across 28 kernel hashes.

### 2.4 Speculative Decoding

Speculative decoding drafts candidate tokens using a lower-cost generator and verifies them in parallel during a single forward pass of the target model.

- **Prompt Lookup / N-Gram Speculation (Zero Extra Weights):**
  Suited for coding, structured JSON extraction, and document processing where input tokens repeat in the output.
  ```sh
  vllm serve <model> --speculative-model [ngram] --num-speculative-tokens 5
  ```
  *Observed Result:* 1.3x to 1.8x speedup in token generation with zero additional VRAM consumption.
- **Draft Model Pairing:**
  Pair a primary model with an aligned smaller draft model (for example, `Qwen2.5-7B` verified with `Qwen2.5-0.5B`):
  ```sh
  vllm serve Qwen/Qwen2.5-7B-Instruct \
    --speculative-model Qwen/Qwen2.5-0.5B-Instruct \
    --num-speculative-tokens 5
  ```
  *Observed Result:* 2.0x to 3.0x decoding acceleration on discrete GPUs with sufficient VRAM headroom.

### 2.5 PyTorch ROCm TunableOp Autotuning

AMD's TunableOp framework is integrated into the container's PyTorch ROCm runtime (`torch.cuda.tunable`). It benchmarks candidate GEMM implementations (Tensile, hipBLASLt, rocBLAS) for each matrix shape and persists the optimal kernel selection. The candidate kernels are the rocBLAS and hipBLASLt kernels shipped for the image's `GPU_TARGETS`; they come from the family or `multiarch` SDK the base was built from.

- **Profiling Phase:**
  ```sh
  podman run -e PYTORCH_TUNABLEOP_ENABLED=1 \
             -e PYTORCH_TUNABLEOP_TUNING=1 \
             -e PYTORCH_TUNABLEOP_FILENAME=/models/tunableop.csv ...
  ```
- **Production Serving Phase:**
  ```sh
  podman run -e PYTORCH_TUNABLEOP_ENABLED=1 \
             -e PYTORCH_TUNABLEOP_TUNING=0 \
             -e PYTORCH_TUNABLEOP_FILENAME=/models/tunableop.csv ...
  ```
- **Observed Result:** 5% to 15% GEMM throughput improvement on non-standard matrix dimensions.

---

## 3. `llama.cpp` Runtime Tuning Levers

### 3.1 Flash Attention (`-fa` / `LLAMA_ARG_FLASH_ATTN=on`)

Flash Attention tiles matrix operations to retain intermediate attention matrices in local GPU scratchpad memory rather than round-tripping to VRAM.

- **CLI Flag:**
  ```sh
  llama-server -m model.gguf -ngl 99 -fa
  ```
- **Container Environment Variable:**
  ```sh
  podman run -e LLAMA_ARG_FLASH_ATTN=on ...
  ```
- **Operational Benefits:**
  - Halves attention VRAM consumption for context lengths exceeding 2,048 tokens.
  - Up to 2x speedup during prompt prefill processing.

### 3.2 KV Cache Quantization (`-ctk` / `-ctv`)

Quantizes Key and Value cache tensors in GPU/system memory:

- **8-Bit Quantization (`q8_0`):**
  ```sh
  llama-server -m model.gguf -ngl 99 -ctk q8_0 -ctv q8_0
  ```
  *Operational Benefit:* Halves KV memory bandwidth requirements with negligible perplexity difference (<0.01). Recommended default for APU deployments.
- **4-Bit Quantization (`q4_0`):**
  ```sh
  llama-server -m model.gguf -ngl 99 -ctk q4_0 -ctv q4_0
  ```
  *Operational Benefit:* Reduces KV memory footprint by 4x, enabling 32K+ context lengths on APUs with limited shared memory pools.

### 3.3 Thread Decoupling (`-t` versus `-tb`)

In `llama.cpp`, batch prompt processing (prefill) and token generation (decode) present distinct CPU compute patterns:

- `-tb <N>` (**Batch Compute Threads**): Set to physical CPU core count (`$(nproc)`) to saturate compute during prompt ingestion.
- `-t <N>` (**Generation Threads**): Set to 4-8 threads to minimize thread synchronization overhead during single-token sequential decoding.

### 3.4 Vulkan Backend (`BACKEND=vulkan`)

The Vulkan image runs llama.cpp on Mesa's RADV driver. The `-fa`, `-ctk`/`-ctv` and thread levers above apply unchanged; the differences are below. Compare against ROCm with `make bench/ab` ([Backend A/B Benchmarking](backend-ab-benchmark.md)).

**Micro-batch (`-ub` / `LLAMA_ARG_UBATCH`).** The best `ubatch` differs by backend. On a Strix Halo (gfx1151) laptop with Qwen3-4B Q4_K_M, Vulkan peaked at `-ub 256` and ROCm at `-ub 1024`; there Vulkan decoded at 76 tok/s against ROCm's 56, prefill was level (about 1700 tok/s) at depth 0, and at 16k depth ROCm led (684 against 575 tok/s). Sweep it per model and per backend (`llama-bench -ub 256,512,1024`) rather than carrying the ROCm value over. A larger `ubatch` also grows the compute buffer.

**Device selection.** `GGML_VK_VISIBLE_DEVICES=<i>[,<j>]` picks Vulkan devices by the index `llama-server` prints at start-up. Without it, ggml-vulkan uses every dedicated and integrated GPU it supports. `MESA_VK_DEVICE_SELECT=list` prints Mesa's device list; `MESA_VK_DEVICE_SELECT=<vid>:<did>` puts that PCI device first.

**Shader cache.** RADV compiles each pipeline on first use. `MESA_SHADER_CACHE_DIR` on a persistent mount keeps them across container starts (`make run BACKEND=vulkan` mounts `.cache/mesa`); `MESA_SHADER_CACHE_MAX_SIZE` raises the 1 GB default cap.

**ggml-vulkan knobs.** Read by `ggml/src/ggml-vulkan/ggml-vulkan.cpp` (checked at b11515); set them to rule a code path in or out when a result looks wrong, not as defaults:

| Variable | Effect |
|---|---|
| `GGML_VK_DISABLE_COOPMAT`, `GGML_VK_DISABLE_COOPMAT2` | Do not use cooperative-matrix (WMMA) shaders, falling back to the scalar matmul path |
| `GGML_VK_DISABLE_INTEGER_DOT_PRODUCT` | Do not use the integer dot product path for quantized matmul |
| `GGML_VK_FORCE_MMVQ`, `GGML_VK_DISABLE_MMVQ` | Force or disable the quantized matrix-vector path used in decode |
| `GGML_VK_DISABLE_F16` | Disable fp16 compute |
| `GGML_VK_PREFER_HOST_MEMORY` | Allocate buffers in host memory |
| `GGML_VK_ALLOW_SYSMEM_FALLBACK` | Allow allocations to fall back to system memory when device memory is exhausted |
| `GGML_VK_DISABLE_FUSION` | Disable operator fusion |
| `GGML_VK_PERF_LOGGER` | Log per-operation timings |

**RADV knobs.** From Mesa's environment variable documentation (`docs/envvars.rst`, Mesa 26.2.3); diagnostic first, performance second:

| Variable | Effect |
|---|---|
| `RADV_DEBUG=info` / `startup` | Print GPU and driver information at start-up; confirms RADV, not lavapipe, is driving the GPU |
| `RADV_DEBUG=hang` | Detect GPU hangs and dump a report |
| `RADV_DEBUG=nocache` | Disable the shader cache (to rule it out) |
| `RADV_DEBUG=nocompute` | Disable the compute queue |
| `RADV_PERFTEST=cswave32` | Wave32 for compute shaders (GFX10+); an experiment to A/B, not a default |
| `RADV_PERFTEST=nogttspill` | Disable spilling allocations to GTT when VRAM is full |
| `RADV_PERFTEST=dmashaders` | Upload shaders to CPU-invisible VRAM, for systems without resizable BAR |
| `RADV_EXPERIMENTAL=bfloat16` | bfloat16 cooperative matrix support on GFX11 to GFX11.5 (RDNA3, RDNA3.5) |
| `ACO_DEBUG` | Debug flags for ACO, RADV's shader compiler |

`VK_DRIVER_FILES` is baked to the RADV manifest so that Mesa's CPU driver (lavapipe) is never selected silently; do not override it unless you mean to.

---

## 4. Host OS and ROCm Driver Configuration

### 4.1 System DMA Control: `HSA_ENABLE_SDMA`

The ROCm runtime uses either dedicated hardware DMA engines or compute-shader blit kernels for memory copies.

- **Integrated APUs (`gfx1150`, `gfx1151`):**
  Set `HSA_ENABLE_SDMA=0` if encountering device initialization timeouts or kernel freezes during large weight allocations:
  ```sh
  -e HSA_ENABLE_SDMA=0
  ```
  *Mechanism:* APUs share memory through the unified system memory controller. Compute blit kernels bypass PCIe and IOMMU hardware DMA queues, executing with low synchronization latency (<5 us).
- **Discrete GPUs (`gfx1201`, `gfx1100`):**
  Retain `HSA_ENABLE_SDMA=1` (default) to utilize direct PCIe 4.0/5.0 bus mastering.
- Neither value is baked into the images; pass it with `-e` at run time.

### 4.2 Queue Depth and Memory Allocations

- **`GPU_MAX_HW_QUEUES=8`:** Increases concurrent hardware execution queues in the HSA driver from 4 to 8, allowing concurrent inference requests to interleave kernel executions on the GPU.
- **`GPU_MAX_ALLOC_PERCENT=100`:** Directs the ROCm driver to allow allocations up to 100% of available memory (older system packages may default to 85%).
- **`HIP_VISIBLE_DEVICES` versus `ROCR_VISIBLE_DEVICES`:** Note that HIP logical indices can diverge from ROCr hardware device indices. Check device mapping with `rocm-smi` prior to pinning.

### 4.3 Linux Transparent Hugepages (THP)

Multi-gigabyte weight tensors benefit from 2 MB hugepages by reducing Translation Lookaside Buffer (TLB) misses in the Linux kernel:

```sh
echo madvise | sudo tee /sys/kernel/mm/transparent_hugepage/enabled
```

Both PyTorch and `llama.cpp` issue `madvise(MADV_HUGEPAGE)` for model weight buffers when supported by the host kernel.

---

## 5. Known Upstream Limits on ROCm

These are vLLM behaviours the images carry unchanged. They bite hardest in a long agent session: one growing conversation, a large prompt re-sent every turn, and the expectation that the prefix cache serves it. Rule them out before attributing a symptom to the image or the GPU. Only the wheel in 5.4 is ROCm-specific; the rest is shared scheduler and frontend code, so a fix upstream removes it here as well.

### 5.1 Hybrid Mamba/SSM Models, Align Mode and Speculative Decoding

A hybrid model (attention layers interleaved with Mamba/SSM layers) caches its recurrent state once per Mamba block. `--mamba-cache-mode align` is the mode vLLM picks while prefix caching is on, and it is what makes block-level prefix reuse possible for those layers. The scheduler aligns prefill chunk ends to `cache_config.block_size`, which `EngineCore` sets to the minimum over the prefix-cacheable KV groups. A speculative drafter that registers a finer prefix-cacheable group drags that minimum below the Mamba block (measured upstream at 64 against a 4544-token block), so chunk ends stop landing on Mamba boundaries, no state is materialised for the boundary the next turn asks for, and the group's retained position no longer coincides with it.

- **Upstream state.** Issue [#68779](https://github.com/vllm-project/vllm/issues/68779) is open (reproduced on v0.34.0), and the fix, pull request [#54076](https://github.com/vllm-project/vllm/pull/54076), has been open since 2026-08-27 with the needs-rebase label. It derives the split grid from the Mamba group's own block size. No fix for #68779 has merged into v0.36.0, so current upstream carries the defect.
- **Symptom.** Zero cache hits, with no warning. Upstream measured about 127 s to the first token for a 225k-token prompt against about 1.5 s with a hit, so an agent client reaches its request timeout, retries, and the retry re-prefills the same prompt. The session looks hung rather than slow.
- **Do not use `--prefix-cache-retention-interval` to buy the hits back.** On releases before PR [#72081](https://github.com/vllm-project/vllm/pull/72081), a positive interval with the misaligned split serves hits from a Mamba state older than the hash claims (measured 1472 tokens behind, with a next-token logprob gap above the cold-against-cold floor). Zero hits is the safer failure. In v0.36.0, PR #72081 rejects any value other than `0` or `None` for Mamba and hybrid Mamba models.
- **Workaround until #54076 lands.** Serve that model without `--speculative-config`, so no finer group drags the grid below the Mamba block, or keep the drafter and accept no reuse. Confirm which one you got with 5.3.

### 5.2 Triton Kernels Compile During Inference

vLLM's Triton kernels are compiled on first use and specialized on constexprs and dtypes that vLLM derives from the shapes it is handed, so the first request of a shape warmup did not enumerate pays a compile inside that request. Warmup covers the compile sizes, the graph capture sizes and scheduler-realistic prefill and decode steps, including speculative steps when a speculative config is set at startup. For LoRA it attaches a dummy adapter of rank 8 at most (the runner uses `min(max_lora_rank, 8)`), so a real adapter at a higher rank is a configuration warmup never ran and compiles on its first request.

The worker arms `jit_monitor` when warmup ends, and any later compile logs:

```text
Triton kernel JIT compilation during inference: <kernel>. This causes a latency spike; consider extending warmup to cover this shape/config.
```

That warning says one thing: the compile succeeded, after warmup, and that request paid the latency spike. It names the kernel so the shape can be tracked down. `--jit-monitor-verbose` adds the constexprs and signature, and `--jit-monitor-mode=error` fails fast instead of warning (a test-time switch, not a serving one).

Compiled kernels persist in `TRITON_CACHE_DIR` (`~/.triton/cache` by default), which `make vllm/run` (alias `vllm-run`) mounts from the host `TRITON_CACHE` directory. A warm cache removes the compile for every shape it has already seen; a new token shape or block configuration is a genuine new compile, and no cache makes that one free.

### 5.3 Cache Reuse Is Invisible Unless the Server Reports It

`usage.prompt_tokens_details`, and with it `cached_tokens`, is omitted unless the server runs with `--enable-prompt-tokens-details`, so without the flag a client cannot tell a hit from a silent miss, and 5.1 cannot be diagnosed from the response. The flag is a `vllm serve` argument: pass it to the server, and the Roundhouse vLLM engine manifest sets it in its fixed arguments, so fleet targets report cache reuse by default. While streaming, the field arrives on the final usage chunk, which the server sends only when the request sets `stream_options.include_usage` (or the server runs with `--enable-force-include-usage`).

On the hybrid configurations of 5.1 the field is not conclusive on its own: cached tokens were reported as 0 for provable hits while the `vllm:prefix_cache_hits_total` counter moved in step with the scheduler's own lookup log. Compare the metric delta as well as the field.

### 5.4 The 0.36 Pin Carries Both Behaviors

The image's vLLM is v0.36.0 (which includes #68917 upstream), built by this project: AMD's index (`https://rocm.frameworks.amd.com/whl-multi-arch/vllm/`) stops at `vllm-0.32.1.dev0+g5df63a720.d20261119.rocm102`, and v0.36.0 needs torch 2.14.0. The newer pin does not lift #68779 or runtime Triton JIT compiles: #54076 has still not merged as of 2026-12-27. Build the wheel with `make vllm-wheel`; `make vllm-candidates` is still how a newer AMD wheel and torch pair is checked, and a pair that passes replaces the built wheel.

---

## 6. Related Guides

- [Container Footprint & Layer Pruning Guide](footprint-pruning.md)
- [Standalone Portable Bundle Extraction](portable-tarballs.md)
- [Backend A/B Benchmarking](backend-ab-benchmark.md)
