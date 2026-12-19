---
type: Decision
title: "ADR 0005: From-Source Lucebox Build for RDNA4 (gfx1201)"
description: Compile Lucebox luce_server from source against the shared ROCm base lineage with targeted HIP build configuration to enable speculative block diffusion decoding on RDNA4 (gfx1201).
status: stable
tags: [adr, lucebox, dflash, gfx1201, rdna4, patches, speculative-decoding]
---

# ADR 0005: From-Source Lucebox Build for RDNA4 (gfx1201)

## Context

Lucebox (`luce_server`, formerly `dflash_server`) provides high-performance speculative block diffusion decoding for accelerated large language model inference.

The upstream project publishes pre-built ROCm container images (`ghcr.io/luce-org/lucebox-hub:rocm`). However, upstream image inspection reveals significant limitations:
1. Upstream images compile GPU kernels strictly targeting `gfx1100` (Radeon RX 7900 series) and `gfx1151` (Strix Halo APU).
2. Modern discrete RDNA4 silicon (`gfx1201` / Radeon AI PRO R9700) is completely omitted from upstream binaries.
3. Attempting to run the upstream container on an RDNA4 host fails with fatal kernel execution errors (`hipErrorNoBinaryForGpu`).
4. Upstream source code contains compilation blockers when built against modern Clang / ROCm toolchains.

## Decision

Build `luce_server` directly from source inside `engines/lucebox/Containerfile.rocm`, extending the shared `rocm-build` lineage, targeting the `GPU_TARGETS` the base was built for, minus targets the engine does not support (default `gfx1100;gfx1151;gfx1201`), and applying three build fixes:
1. Keep an idempotent wavefront size guard patch for older commits while upstream now gates it on `__HIP_DEVICE_COMPILE__` to eliminate host-pass compilation errors.
2. Force `-DCMAKE_POSITION_INDEPENDENT_CODE=ON` to allow linking static support libraries into executable targets, and configure with the canonical `LUCE_*` CMake options (since upstream's legacy `DFLASH27B_*` shim omits `ENABLE_BSA`).
3. Exclude `gfx1150` from default targets due to a `rocWMMA 2.0.0` architecture gap, and support an optional Block-Sparse-Attention (BSA) build lane backed by native `rocWMMA` sparse FlashAttention kernels (`LUCEBOX_ENABLE_BSA=ON`).

## Status

Accepted. Enforced in `engines/lucebox/Containerfile.rocm`, `engines/lucebox/lucebox.mk`, and `engines/lucebox/patches/lucebox.patch.sh`.

## Rationale & Upstream Build Blockers Resolved

Compiling `Lucebox` against the relocatable TheRock SDK required resolving three technical blockers:

### 1. Wavefront-Guard Host-Pass False Positive
In `server/src/flashprefill_kernels.hip.cu`, upstream code asserts that RDNA architectures execute with a wavefront size of 32 threads:
```cpp
#if defined(__AMDGCN_WAVEFRONT_SIZE__) && (__AMDGCN_WAVEFRONT_SIZE__ != 32)
#error "flashprefill requires wavefront size 32"
#endif
```
When compiling HIP source files, Clang executes two distinct passes:
- **Device Pass**: Defines `__HIP_DEVICE_COMPILE__` and sets `__AMDGCN_WAVEFRONT_SIZE__=32` for RDNA targets.
- **Host Pass**: Compiles CPU host code. On the host pass, `__AMDGCN_WAVEFRONT_SIZE__` defaults to 64 (the legacy AMD wavefront default).

Because the upstream preprocessor check was not gated on device compilation, Clang evaluated the condition during the host pass, saw `__AMDGCN_WAVEFRONT_SIZE__ == 64`, and triggered the `#error` aborting compilation.
**Fix**: Upstream now gates the check on `__HIP_DEVICE_COMPILE__` directly (and newer commits removed `server/src/flashprefill_kernels.hip.cu` when retiring FlashPrefill/BSA). `engines/lucebox/patches/lucebox.patch.sh` skips the rewrite when the file is absent or already guarded, and keeps the `sed` rewrite for older commits:
```cpp
#if defined(__HIP_DEVICE_COMPILE__) && defined(__AMDGCN_WAVEFRONT_SIZE__) && (__AMDGCN_WAVEFRONT_SIZE__ != 32)
```

### 2. Static Library Missing Position-Independent Code (`-fPIC`) and `LUCE_*` Rename
The CMake build system compiles an intermediate static library (`luce_common`, formerly `dflash_common`). On modern Linux distributions (Fedora 44/45), executables are built as Position-Independent Executables (PIE) by default.
When the LLVM linker (`ld.lld`) attempted to link non-PIC object files from `luce_common.a` / `dflash_common.a` into the PIE executable `luce_server` (formerly `dflash_server`), it failed with relocation errors against read-only segments:
```text
ld.lld: error: relocation R_X86_64_32S cannot be used against local symbol; recompile with -fPIC
```
**Fix**: CMake configuration enforces `-DCMAKE_POSITION_INDEPENDENT_CODE=ON`, ensuring all static archives are compiled with `-fPIC`, and uses the canonical `LUCE_*` options (`-DLUCE_GPU_BACKEND=hip`, `-DLUCE_HIP_ARCHITECTURES`, `-DLUCE_HIP_SM80_EQUIV=ON`, `-DLUCE_FA_ALL_QUANTS=OFF`, `-DLUCE_ENABLE_BSA`, `-DLUCE_TESTS=OFF`) plus `/etc/ld.so.conf.d/lucebox-ggml.conf` for the `ggml-hip` shared libraries and `share/` runtime assets (`status.html`, `share/deepseek41/`, `share/model_cards/`). Because `server/cmake/ImageCodecs.cmake` builds static `libjpeg-turbo` via `ExternalProject_Add` without forwarding `CMAKE_POSITION_INDEPENDENT_CODE`, `engines/lucebox/patches/lucebox.patch.sh` also inserts `-DCMAKE_POSITION_INDEPENDENT_CODE=ON` into `_luce_jpeg_cmake_args`.

### 3. rocWMMA Architecture Gap and Native BSA Lane
Upstream Block-Sparse-Attention (BSA) features were initially designed around CUDA and CUTLASS headers. On AMD hardware, sparse FlashAttention is implemented via `rocWMMA`.
However, `rocWMMA 2.0.0` in the current ROCm SDK does not define hardware matrix multiplication intrinsics for integrated RDNA3.5 APUs (`gfx1150`).
**Fix**:
- `LUCEBOX_GPU_TARGETS` defaults to `GPU_TARGETS` minus `gfx1150` (until patched upstream) and the CDNA targets (wave64), which gives `gfx1100;gfx1151;gfx1201` for the default set. An explicit value must be a subset of `GPU_TARGETS`, because the image builds on the base for that set.
- An explicit BSA build option (`ENABLE_BSA=ON`) is provided. When enabled, CMake compiles native `rocWMMA` sparse-FA kernels, and the build stage verifies the presence of the `launch_bsa_sparse_flash_forward_bf16` symbol using `nm`.

## Empirical Verification on RDNA4

Hardware validation on a physical Radeon AI PRO R9700 (`gfx1201`) confirmed the following performance characteristics:
- **Throughput Acceleration**: 2.87x to 3.59x faster decoding compared to traditional autoregressive generation.
- **Token Acceptance**: 45.7% speculative token acceptance rate on standard benchmarks.
- **Image Footprint**: Container image footprint reduced from 3.8 GB (upstream) down to 1.2 GB by pruning unnecessary build trees and static dependencies.

## Consequences

### Positive
- Delivers native support for speculative block diffusion decoding on RDNA4 hardware omitted by upstream.
- Produces a streamlined, minimal container image (1.2 GB) aligned with the shared base lineage.

### Negative
- Requires maintaining local build patches until upstream merges host-pass wavefront guards and CMake PIC improvements.
- Temporarily excludes `gfx1150` APUs from the build target list when BSA is required.

## References
- [Inference Runtimes Architecture & Trade-offs](../architecture/inference-runtimes.md)
- [Container Footprint & Layer Pruning Guide](../guides/footprint-pruning.md)
- [ADR 0001: Retention of rocm-comgr on RDNA4 (gfx1201)](0001-comgr-retention-gfx1201.md)
