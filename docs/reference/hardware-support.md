---
type: Reference
title: AMD Hardware Support & Architecture Matrix
description: Hardware compatibility matrix, architecture characteristics, memory configurations, and execution constraints across AMD RDNA3, RDNA3.5, RDNA4, and CDNA silicon.
status: stable
tags: [reference, hardware, matrix, architectures, rdna, cdna, rocm]
---

# AMD Hardware Support & Architecture Matrix

This reference documents hardware specifications, microarchitectural traits, memory systems, and execution constraints for AMD graphics silicon targeted by these images.

---

## 1. Architectural Overview & Hardware Generations

The container suite targets modern AMD consumer, workstation, and datacenter hardware across RDNA3, RDNA3.5, RDNA4, and CDNA families.

| LLVM Target | Architecture | Commercial Hardware | Wavefront Size | Matrix Units | Memory Architecture | Default Build Status |
|---|---|---|---|---|---|---|
| `gfx1100` | RDNA3 | Radeon RX 7900 XTX / 7900 XT / 7900 GRE (Navi 31) | Wave32 (Default) / Wave64 | 2nd Gen WMMA | Dedicated GDDR6 (20-24 GB, up to 960 GB/s) | Enabled (`GPU_TARGETS`) |
| `gfx1150` | RDNA3.5 | Ryzen AI 9 HX 370 / HX 375 (Radeon 890M / 880M, Strix Point) | Wave32 (Default) / Wave64 | Enhanced WMMA + FP8 | Unified LPDDR5x (128-bit, shared system RAM) | Enabled (`GPU_TARGETS`) |
| `gfx1151` | RDNA3.5 | Ryzen AI Max+ 395 / 390 / 385 (Strix Halo) | Wave32 (Default) / Wave64 | Enhanced WMMA + FP8 | Unified LPDDR5x (256-bit, up to 128 GB pool) | Enabled (`GPU_TARGETS`) |
| `gfx1201` | RDNA4 | Radeon AI PRO R9700 / RX 9070 (Navi 48) | Wave32 (Native only) | 3rd Gen Matrix + Native FP8 | Dedicated GDDR6 (16-32 GB, PCIe 5.0) | Enabled (`GPU_TARGETS`) |
| `gfx908` | CDNA1 | AMD Instinct MI100 | Wave64 (Native) | MFMA Matrix Cores | Dedicated HBM2 (32 GB, 1.2 TB/s) | Opt-in (`ENABLE_CDNA=1`) |
| `gfx90a` | CDNA2 | AMD Instinct MI210 / MI250 / MI250X | Wave64 (Native) | MFMA Matrix Cores | Dedicated HBM2e (64-128 GB, up to 3.2 TB/s) | Opt-in (`ENABLE_CDNA=1`) |
| `gfx942` | CDNA3 | AMD Instinct MI300A / MI300X | Wave64 (Native) | MFMA Matrix Cores | Dedicated HBM3 (up to 192 GB, 5.3 TB/s) | Opt-in (`ENABLE_CDNA=1`) |

### 1.1 XDNA2 NPU (not a GPU target)

The Ryzen AI parts that carry `gfx1150` and `gfx1151` also carry an XDNA2 NPU, which the FastFlowLM image ([ADR 0007](../adr/0007-fastflowlm-npu-image.md)) drives instead of a GPU. It is not selected by `GPU_TARGETS` and needs no ROCm or Vulkan.

| Property | Value |
|---|---|
| PCI id | `1022:17f0` (Strix, Krackan and Strix Halo Neural Processing Unit) |
| Host driver | in-tree `amdxdna`, firmware from `linux-firmware` (`amdnpu/`) |
| Device node | `/dev/accel/accel0` |
| Container needs | the node, `--ulimit memlock=-1:-1`; no `/dev/kfd`, no `/dev/dri` |
| Measured on | Ryzen AI 9 HX 470, 8 columns, firmware 1.1.2.64, `amdxdna` 0.10 |
| Memory | shares the SoC's LPDDR5x with the iGPU; running both costs each some throughput |

---

## 2. Target Architecture Specifications

### 2.1 `gfx1100` (Navi 31, RDNA3)

`gfx1100` represents AMD flagship discrete RDNA3 consumer and professional desktop GPUs.

- **Silicon:** Navi 31 (Chiplet design with 5nm GCD and 6nm MCDs).
- **Representative Products:** AMD Radeon RX 7900 XTX (24 GB GDDR6), Radeon RX 7900 XT (20 GB GDDR6), Radeon PRO W7900 (48 GB GDDR6).
- **Execution Units:** Dual-issue SIMD32 compute units. Supports dual execution modes: Wave32 (standard for graphics and compute) and Wave64 (vector operations split across two cycles).
- **Matrix Acceleration:** 2nd Generation Wave Matrix Multiply-Accumulate (WMMA) hardware instructions supporting FP16, BF16, INT8, and INT4 tensor operations.
- **Memory Configuration:** Discrete high-bandwidth GDDR6 memory connected over a 320-bit or 384-bit bus, delivering up to 960 GB/s peak memory bandwidth.
- **Runtime Configuration:**
  - Standard PCIe hardware direct memory access is supported: `HSA_ENABLE_SDMA=1`.
  - Classic Tensile AOT and rocBLAS GEMM kernels cover all standard llama.cpp and vLLM batch shapes.
  - Flash attention operates via both Triton and Composable Kernel backends.

---

### 2.2 `gfx1150` (Strix Point, RDNA3.5)

`gfx1150` powers AMD Ryzen AI 300 series mobile and desktop APU processors with integrated graphics.

- **Silicon:** Strix Point monolithic 4nm APU die.
- **Representative Products:** AMD Radeon 890M (16 CUs, Ryzen AI 9 HX 370 / HX 375), AMD Radeon 880M (12 CUs, Ryzen AI 9 365).
- **Execution Units:** RDNA3.5 microarchitecture with dual-issue SIMD32 units, tuned for energy efficiency and low memory access latency.
- **Matrix Acceleration:** Enhanced WMMA units with hardware support for 8-bit floating point formats: `fp8_e4m3` and `fp8_e5m2`.
- **Memory Configuration:** Unified system memory architecture. Employs a 128-bit dual-channel LPDDR5x-7500 bus shared dynamically between the CPU and GPU. VRAM allocation is managed dynamically through GTT/system memory pools (up to 32 GB or 64 GB available to the GPU).
- **Load-Bearing Constraints & Configuration:**
  1. **SDMA Blit Tuning:** `HSA_ENABLE_SDMA=0` is a run-time tuning knob and is not baked into any image. The hardware SDMA engine on integrated APUs can encounter IOMMU timeouts or driver hangs during large continuous weight transfers; if they occur, setting `HSA_ENABLE_SDMA=0` directs the runtime to execute compute-shader blit kernels, which bypass the hardware DMA queues and synchronize within 5 microseconds.
  2. **Device Wheel Requirement:** The go-forward multi-arch PyTorch stack ships device kernels in separate wheels, one per GPU target; the build installs `amd_torch_device_gfx1150` when `gfx1150` is in `GPU_TARGETS`. Without this `.kpack` payload, kernel invocations fail with `hipErrorInvalidImage`.
  3. **Memory Bandwidth Conservation:** Because 128-bit LPDDR5x provides approximately 120 GB/s bandwidth, memory bus saturation is the primary decoding bottleneck. Operators must utilize KV cache quantization (`--kv-cache-dtype fp8` in vLLM or `-ctk q8_0 -ctv q8_0` in llama.cpp) to cut bus traffic in half.
  4. **Upstream rocWMMA 2.0.0 Gap:** The upstream rocWMMA 2.0.0 header files lack architecture definitions for `gfx1150`. Consequently, `LUCEBOX_GPU_TARGETS` excludes `gfx1150` by default (`gfx1100;gfx1151;gfx1201`).

---

### 2.3 `gfx1151` (Strix Halo, RDNA3.5 High-Compute APU)

`gfx1151` is the high-compute implementation of RDNA3.5 designed for high-performance workstations and AI PCs.

- **Silicon:** Strix Halo multi-chiplet APU.
- **Representative Products:** AMD Ryzen AI Max+ 395 (40 CUs), AMD Ryzen AI Max 390 (32 CUs), AMD Ryzen AI Max 385 (32 CUs).
- **Execution Units:** Scaled RDNA3.5 compute array containing up to 40 Compute Units (2,560 stream cores).
- **Matrix Acceleration:** Enhanced WMMA supporting native FP8 (`fp8_e4m3`, `fp8_e5m2`), FP16, and BF16 formats.
- **Memory Configuration:** Wide 256-bit quad-channel LPDDR5x-8000 memory interface. Provides up to 256 GB/s memory bandwidth across a shared pool of up to 128 GB unified system RAM. Up to 96 GB or 112 GB can be mapped directly into the GPU address space.
- **Execution Characteristics:**
  - Serves large models (70B parameter models at 4-bit or 8-bit precision) entirely in unified RAM without requiring multiple discrete GPUs.
  - Delivers more than double the memory bandwidth of standard mobile APUs, significantly alleviating token decode bottlenecks.
  - Fully compatible with `engines/lucebox/Containerfile.rocm` and standard multi-arch target lists.

---

### 2.4 `gfx1201` (Navi 48, RDNA4)

`gfx1201` is the RDNA4 discrete GPU target powering AMD next-generation gaming and workstation hardware.

- **Silicon:** Navi 48 (Monolithic 4nm architecture).
- **Representative Products:** AMD Radeon AI PRO R9700 (32 GB GDDR6), AMD Radeon RX 9070 series.
- **Execution Units:** Native 32-wide wavefront execution (Wave32 only). Hardware legacy Wave64 mode and vector splitting paths are retired in hardware, ensuring deterministic single-cycle scheduling for 32-wide warps.
- **Matrix Acceleration:** 3rd Generation Matrix Units featuring native hardware acceleration for FP8 formats (`fp8_e4m3` and `fp8_e5m2`), alongside FP16 and BF16 tensor operations.
- **Load-Bearing Constraints & Configuration:**
  1. **`rocm-comgr` is Strictly Load-Bearing:** `libamd_comgr.so` (13.6 MB) is listed in the ELF `NEEDED` entries of `libamdhip64.so` on the TheRock SDK used by these images, and removing it breaks HIP at load. Where comgr is loaded lazily, removing it on `gfx1201` still lets binaries start but makes HIP device enumeration fail silently, reporting zero usable GPUs and dropping inference servers to CPU execution (0% VRAM offload). Pre-compiled AOT kernels do not bypass this requirement. `rocm-comgr` must be retained in all runtime images.
  2. **Never Strip ROCm Shared Libraries:** ROCm SDK libraries (such as `librocblas.so.5` and `librocsolver.so.0`) are linked with 64K page alignment. Running standard binutils `strip` resets PT_LOAD segment alignment to 4K, which causes the Linux dynamic linker to reject the binaries at load time (`ELF load command address/offset not page-aligned`).
  3. **AITER Disabled:** The AMD AITER acceleration package contains CDNA-specific machine code that executes invalid instructions on RDNA4. `VLLM_ROCM_USE_AITER=0` is required and baked into `engines/vllm/Containerfile.rocm`.
  4. **Triton Flash-Attention Backend:** RDNA4 attention dispatch uses the AMD Triton backend (`FLASH_ATTENTION_TRITON_AMD_ENABLE=TRUE`) rather than Composable Kernel.
  5. **Device Wheel Requirement:** PyTorch kernel dispatch requires the `amd_torch_device_gfx1201` wheel containing `.kpack` GPU binaries; the build installs it when `gfx1201` is in `GPU_TARGETS`.
  6. **BLAS Kernel Scope:** rocBLAS and hipBLASLt kernels come from the family or `multiarch` SDK tarball selected by `FAMILY` and are scoped to `GPU_TARGETS`.

---

### 2.5 CDNA Family: `gfx908`, `gfx90a`, `gfx942` (Instinct Accelerators)

The CDNA architecture family powers AMD Instinct datacenter accelerators.

- **Architectures & Targets:**
  - `gfx908`: CDNA1 architecture (AMD Instinct MI100, 32 GB HBM2).
  - `gfx90a`: CDNA2 architecture (AMD Instinct MI210, MI250, MI250X, 64-128 GB HBM2e).
  - `gfx942`: CDNA3 architecture (AMD Instinct MI300A, MI300X, 128-192 GB HBM3).
- **Execution Units:** Native 64-wide wavefront execution (Wave64).
- **Matrix Acceleration:** Matrix Fused Multiply-Add (MFMA) instructions executing across high-density Matrix Cores.
- **Memory Systems:** Dedicated High Bandwidth Memory (HBM2, HBM2e, HBM3) delivering 1.2 TB/s to 5.3 TB/s memory throughput.
- **Build Integration:**
  - Opt-in via `ENABLE_CDNA=1` (defined in `versions/amd.mk`).
  - Excluded by default to minimize container image footprint and build duration for RDNA edge and workstation use cases.
  - When enabled, supports full upstream Composable Kernel (CK) and AITER acceleration modules.

---

## 3. Microarchitectural Feature Comparison Matrix

| Feature / Trait | `gfx1100` (RDNA3) | `gfx1150` (RDNA3.5 APU) | `gfx1151` (RDNA3.5 APU) | `gfx1201` (RDNA4) | `gfx942` (CDNA3) |
|---|---|---|---|---|---|
| **Native Wavefront Size** | Wave32 / Wave64 | Wave32 / Wave64 | Wave32 / Wave64 | Wave32 (Strict) | Wave64 (Strict) |
| **Matrix Instruction Set** | 2nd Gen WMMA | Enhanced WMMA | Enhanced WMMA | 3rd Gen Matrix | MFMA Cores |
| **Native FP8 Hardware** | No | Yes | Yes | Yes | Yes |
| **Memory Subsystem** | Dedicated GDDR6 | Unified LPDDR5x (128-bit) | Unified LPDDR5x (256-bit) | Dedicated GDDR6 | Dedicated HBM3 |
| **Peak Bandwidth** | Up to 960 GB/s | Up to 120 GB/s | Up to 256 GB/s | Up to 600 GB/s | Up to 5,300 GB/s |
| **`HSA_ENABLE_SDMA`** | `1` | `0` if timeouts occur | `0` if timeouts occur | `1` | `1` |
| **comgr Requirement** | Non-critical init | Non-critical init | Non-critical init | **Strictly Required** | Standard HSA |
| **`VLLM_ROCM_USE_AITER`** | `0` | `0` | `0` | `0` | `1` |
| **Flash Attention Implementation** | Triton / CK | Triton | Triton | Triton | Composable Kernel / AITER |
| **PyTorch Device Wheel (`.kpack`)** | `amd_torch_device_gfx1100` | `amd_torch_device_gfx1150` | `amd_torch_device_gfx1151` | `amd_torch_device_gfx1201` | `amd_torch_device_gfx942` |
