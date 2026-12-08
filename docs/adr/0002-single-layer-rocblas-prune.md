---
type: Decision
title: "ADR 0002: Scope rocBLAS Kernels Before the Shipped Layer"
description: Scope per-arch kernel data (Tensile, kpack, MIOpen) to GPU_TARGETS in the same RUN that unpacks the SDK, because OverlayFS cannot reclaim bytes deleted in a later layer.
status: stable
tags: [adr, rocm, rocblas, overlayfs, layers, pruning]
---

# ADR 0002: Scope rocBLAS Kernels Before the Shipped Layer

## Context

`rocBLAS` is AMD's GPU-accelerated Basic Linear Algebra Subprograms library. Its performance relies on Tensile, an internal benchmark-driven code generator that pre-compiles hundreds of GEMM (General Matrix Multiply) kernel combinations for specific GPU architectures.

These pre-compiled Tensile kernels are distributed as large binary files (`.dat` and `.hsaco`) located under `/opt/rocm/lib/rocblas/library/`. For a complete ROCm SDK distribution covering CDNA (`gfx908`, `gfx90a`, `gfx942`) and RDNA (`gfx1100`, `gfx1150`, `gfx1201`), Tensile kernel libraries consume between 2.5 GB and 4.5 GB of disk space.

On TheRock 10.x, `librocblas.so` carries no device code (its `.hip_fatbin` is empty). It loads device code at runtime from `../.kpack/blas_lib_<arch>.kpack` relative to `lib/`, that is `/opt/rocm/.kpack`. A base that ships the Tensile files but no `.kpack` fails rocBLAS-only kernels (for example GEMV) with `hipErrorInvalidKernelFile`.

When packaging container images, a common pattern is to install full upstream dependencies in a parent layer and execute cleanup commands (`rm -rf`) in a later layer. That pattern does not reduce image size.

## Decision

`librocblas`, `lib/hipblaslt/library`, their Tensile kernel libraries, and `.kpack` device code ship in the shared `rocm-runtime` base, scoped to the configured `GPU_TARGETS` before they reach any shipped layer:
1. The `build` stage of `bases/rocm/Containerfile` unpacks the SDK tarball with `tar` in a single `RUN` (the tarball is bind-mounted, not `ADD`ed) and in that same `RUN` deletes the per-arch kernel data of every arch outside `GPU_TARGETS`: any path under `lib/` (except `lib/llvm`), `.kpack/` or `share/miopen/` whose name contains a gfx arch token matching none of `GPU_TARGETS`. Compiler, headers and tools are untouched. Both `rocm-build` and `rocm-runtime` are therefore scoped.
2. The same `RUN` fails the build if any GPU target has zero rocBLAS kernel files, so `FAMILY` must cover `GPU_TARGETS`.
3. The `prune` stage (never shipped) copies the already-scoped `lib/rocblas/library`, `lib/hipblaslt/library` (205 MB total across the four default targets on TheRock `10.1.0a20260822`: `gfx1150` 8.4 MB, `gfx1100` 10.9 MB, `gfx1151` 13.2 MB, `gfx1201` 172.8 MB), and `.kpack`; the `runtime` stage receives them in a single `COPY`. Shipping `lib/hipblaslt/library` in `rocm-runtime` prevents `rocblaslt error: Cannot read "TensileLibrary_lazy_gfx1201.dat"` fallback in `llamacpp` and other consumers without duplicating it in `vllm`.
4. Server Containerfiles install no rocBLAS/hipBLASLt kernel data and run no pruning in later layers. The vLLM `closure` stage adds the remaining `.kpack` files for the targets (fft, rand, rccl, hiptensor, rocalution) to `${ROCM_PATH}/.kpack`.
5. The general rule behind this: never delete files in a later layer to save space; scope them before the layer that ships them.

## Status

Accepted. Enforced in `bases/rocm/Containerfile`.

## Rationale & OverlayFS Mechanics

This decision is dictated by the copy-up mechanics of container storage drivers (OverlayFS):

1. **OverlayFS Layer Immutability**: Container images are composed of immutable stacked layers. When a file is created in Layer N, it is permanently written into the tarball archive representing Layer N.
2. **Deletion as Whiteout**: If a subsequent Layer N+1 runs `rm -rf /opt/rocm/lib/rocblas/library/*gfx9*`, OverlayFS does not remove the bytes from Layer N. Instead, Layer N+1 records a whiteout character device or opaque extended attribute (`trusted.overlay.opaque`).
3. **Registry and Network Impact**: When pushing or pulling the container, both Layer N (containing all architectures) and Layer N+1 (containing whiteout markers) are transferred across the network. The deletion saves zero bandwidth and zero download storage.
4. **Scoping in the Unpack Layer**: Unpacking and deleting in one `RUN` means the unneeded architectures never exist in any layer, so the shipped kernel payload contains only the required GPU targets.

## Consequences

### Positive
- Prevents multi-gigabyte layer bloat across container registries.
- Keeps images within this project's per-layer budget (5.5 GB uncompressed, ~1.8 GB compressed).
- A single shared base serves every server build for the same `GPU_TARGETS`, with no per-server rocBLAS install.

### Negative
- Builds fail rather than ship an arch with no BLAS kernels when `FAMILY` does not cover `GPU_TARGETS`.
- The base is tied to one `GPU_TARGETS` set, so base tags carry the target set and a server build must use the same `GPU_TARGETS` as the bases it builds on.
- `rocm-runtime` is a base for downstream stages, not a standalone serving image.

## References
- [Shared ROCm SDK Base Lineage](../architecture/base-lineage.md)
- [Container Footprint & Layer Pruning Guide](../guides/footprint-pruning.md)
- [ADR 0001: Retention of rocm-comgr on RDNA4 (gfx1201)](0001-comgr-retention-gfx1201.md)
