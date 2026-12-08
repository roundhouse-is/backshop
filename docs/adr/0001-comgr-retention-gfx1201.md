---
type: Decision
title: "ADR 0001: Retention of rocm-comgr on RDNA4 (gfx1201)"
description: Retain libamd_comgr.so across all slim runtime base images to prevent silent device enumeration failure and fallback to CPU on RDNA4 hardware.
status: stable
tags: [adr, rocm, comgr, gfx1201, rdna4, runtime]
---

# ADR 0001: Retention of rocm-comgr on RDNA4 (gfx1201)

## Context

`rocm-comgr` (`libamd_comgr.so`, Code Object Manager, 13.6 MB on TheRock 10.1.0a20260822) manages compilation, assembly, and linking of AMD code objects.

During container footprint optimization sweeps, static inspection of the runtime library closure suggested that `libamd_comgr.so` was a candidate for removal:
1. On SDK builds that load comgr lazily, `readelf -d` on `libamdhip64.so` does not declare `libamd_comgr.so` in its `DT_NEEDED` dynamic tags. (On TheRock 10.1.0a20260822, `libamdhip64.so` does list `libamd_comgr.so.3` as `NEEDED`.)
2. Inference binaries (such as `llama-server`) and PyTorch extensions ship pre-compiled Ahead-Of-Time (AOT) machine code (`.hsaco`) for targeted GPU architectures (`gfx1201`, `gfx1150`).
3. Running commands such as `llama-server --version` or executing simple ELF dependency checks succeeds without error even when `libamd_comgr.so` is absent from the container filesystem.

This created the impression that `comgr` was exclusively a build-time compiler dependency unnecessary for production inference serving.

## Decision

`libamd_comgr.so` must be strictly retained in all ROCm runtime base images (`rocm-runtime`) and all downstream serving images across all target architectures, with explicit priority on RDNA4 (`gfx1201`).

Removing `libamd_comgr.so` from any runtime stage is classified as a breaking build violation.

## Status

Accepted. Enforced in `Containerfile.rocm-therock` (stage `prune`) and tracked as invariant §3.1 in `AGENTS.md`.

## Rationale & Empirical Hardware Evidence

The operational requirement for `libamd_comgr.so` is rooted in the initialization mechanics of the HIP runtime:

1. **Lazy Dynamic Loading (`dlopen`)**: on SDK builds where `libamdhip64` does not link to `comgr` at link time, it issues a runtime `dlopen("libamd_comgr.so")`. Where it is `NEEDED` (TheRock 10.1.0a20260822), removing the library breaks HIP at load. The invariant is the same either way.
2. **Device Discovery Dependency**: Critically, HIP invokes `comgr` during device enumeration and capability discovery when initializing the driver interface, before any kernel compilation or execution is attempted.
3. **Hardware-Measured Failure Mode on RDNA4 (Radeon AI PRO R9700, `gfx1201`)**:
   - **Comgr Absent**: When `libamd_comgr.so` was pruned, `llama-server` started without dynamic linker errors, but HIP device initialization reported zero usable devices:
     ```text
     ggml_hip_init: found 0 usable HIP devices
     warning: no usable GPU found, falling back to CPU
     ```
     The process silently dropped to host CPU execution, allocating 0% VRAM across all physical GPUs. Inference throughput dropped from 266 tokens/second to 0.4 tokens/second.
   - **Comgr Restored**: Restoring `libamd_comgr.so` into `/opt/rocm/lib` without changing any other binary or library allowed HIP to enumerate the device correctly:
     ```text
     ggml_hip_init: found 1 usable HIP devices
     Device 0: AMD Radeon Graphics, compute capability 12.0
     ```
     Full VRAM offloading was restored, achieving 266 tokens/second on identical test weights.

Pre-compiled device code does not bypass this check because the failure occurs at the driver device topology discovery level rather than the kernel dispatch level.

## Consequences

### Positive
- Prevents silent, catastrophic degradation of GPU inference servers to CPU execution.
- Ensures reliable device enumeration across RDNA4 discrete hardware and RDNA3/3.5 APUs.

### Negative
- Increases the slim `rocm-runtime` image footprint by approximately 14 MB.

## References
- [Shared ROCm SDK Base Lineage](../architecture/base-lineage.md)
- [Container Footprint & Layer Pruning Guide](../guides/footprint-pruning.md)
