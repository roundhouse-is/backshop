---
type: Decision
title: "ADR 0003: Absolute Prohibition of Stripping ROCm Shared Libraries"
description: Strictly prohibit running binutils strip on ROCm shared libraries due to 64K max-page-size alignment corruption and runtime ELF loader rejection.
status: stable
tags: [adr, rocm, elf, strip, binutils, memory-alignment]
---

# ADR 0003: Absolute Prohibition of Stripping ROCm Shared Libraries

## Context

In conventional Linux container optimization, stripping debug symbols and non-essential ELF sections using GNU binutils `strip` (or `strip --strip-unneeded`) is a standard practice to reduce binary and library sizes.

During early footprint reduction efforts on ROCm 7.15+ and 10.1+ SDK components, automated stripping scripts were applied to shared libraries located in `/opt/rocm/lib` (such as `librocblas.so.5`, `librocsolver.so.0`, `libamdhip64.so`) and PyTorch `.so` C++ extensions inside virtual environments.

## Decision

Running `strip` or equivalent binary rewriting utilities on ROCm shared libraries and PyTorch dynamic extensions is strictly prohibited across all build stages, Containerfiles, and extraction scripts.

Symbol table and debug section cleanup must rely exclusively on the build-time compiler configuration (`-DCMAKE_BUILD_TYPE=Release`) during compilation from source; the `llama-*` binaries are not stripped after the build, rather than post-compilation stripping of upstream vendor libraries.

## Status

Accepted. Enforced as a fundamental build invariant across the repository and documented in `AGENTS.md §3.4`.

## Rationale & ELF Loader Diagnostics

This prohibition is required due to an incompatibility between modern ROCm link-time page alignment and GNU binutils stripping behavior:

1. **64K Max Page Size Linkage**: High-performance ROCm shared libraries are linked using `-z max-page-size=65536` (64 KB). This alignment is required to support Linux kernels running with 64K memory page configurations (common on enterprise architectures) and huge-page memory mappings.
2. **Segment Rewriting by Binutils Strip**: When GNU `strip` (as packaged in Fedora, CentOS, and RHEL) processes an ELF shared object, it rewrites the program header table (`PT_LOAD` segments). Binutils assumes a default 4 KB page alignment (`max-page-size=4096`). When it rewrites the headers, it forces 4K alignment on the virtual addresses while leaving file offset intervals aligned to 64K.
3. **Runtime Loader Rejection**: When the Linux dynamic linker (`ld.so`) attempts to memory-map (`mmap`) the stripped library at container runtime, the operating system kernel detects an inconsistent alignment between file offsets and virtual memory boundaries. The kernel rejects the mapping immediately with the following fatal error:
   ```text
   llama-server: error while loading shared libraries: librocblas.so.5: ELF load command address/offset not page-aligned
   ```
   This failure occurs identically across `llama-server`, `python` when executing `import torch`, and `dflash_server`.
4. **Negligible Storage Recovery**: Inspection of ROCm `.so` files shows that 90% to 95% of their size consists of embedded GPU device code (AMD HSA Code Objects, `.hsaco`) stored in custom ELF notes and text sections. `strip` does not remove these sections because they are marked as allocatable program code. The actual byte reduction achieved by `strip` on ROCm libraries is negligible (less than 1% to 2%), while introducing total binary corruption.

## Consequences

### Positive
- Completely eliminates runtime `ELF load command address/offset not page-aligned` crashes.
- Ensures binary compatibility across diverse Linux host kernels and memory management configurations.

### Negative
- Non-debug symbol tables remain present in ROCm shared libraries, adding a small amount of non-allocatable metadata.
- Footprint reduction must focus on dependency exclusion, unneeded architecture pruning, and de-vendoring rather than binary stripping.

## References
- [Shared ROCm SDK Base Lineage](../architecture/base-lineage.md)
- [Container Footprint & Layer Pruning Guide](../guides/footprint-pruning.md)
- [ADR 0001: Retention of rocm-comgr on RDNA4 (gfx1201)](0001-comgr-retention-gfx1201.md)
