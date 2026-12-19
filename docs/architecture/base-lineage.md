---
type: Architecture
title: Shared ROCm SDK Base Lineage
description: Multi-stage container architecture, relocatable TheRock SDK tree, compiler versus runtime stage separation, layer caching, and ABI consistency.
status: stable
tags: [architecture, rocm, base-image, therock, layers, abi]
---

# Shared ROCm SDK Base Lineage

The project builds all downstream ROCm inference images on top of a single, version-parameterized ROCm SDK lineage defined in `bases/rocm/Containerfile`. This architecture decouples ROCm installations from host operating system package managers, prevents ABI drift between compilation and runtime environments, and optimizes layer caching across edge deployment targets.

## 1. Multi-Stage Docker Graph

The base lineage is structured as a single multi-stage build file with three distinct stages: `build`, `prune`, and `runtime`.

```mermaid
flowchart TD
    F["registry.fedoraproject.org/fedora-minimal:45@digest"] --> B["stage: build<br/>(rocm-build)"]
    F --> R["stage: runtime<br/>(rocm-runtime)"]
    B --> P["stage: prune<br/>(never shipped)"]
    P -- "COPY /slim" --> R
    T[("TheRock SDK tarball<br/>therock/dist")] -. "bind mount, tar in one RUN" .-> B
```

- **build** (`rocm-build`): unpacks the TheRock relocatable SDK into `/opt/rocm` with `tar` in one `RUN` (tarball bind-mounted, not `ADD`ed) and drops per-arch kernel data outside `GPU_TARGETS` in that same `RUN`. Host toolchain: gcc-c++, cmake, ninja-build, ccache, git. SDK toolchain: amdclang++, hipconfig, ROCm headers, CMake configs. Footprint: 9.5 GB (gfx1150) to 12.2 GB (four default targets).
- **prune** (built `FROM` build, never shipped): computes the slim runtime closure in `/slim`. Retains the load-bearing runtime libraries (`libamdhip64`, `comgr`, `rocBLAS`, `hipBLASLt`, `liborigami`, `libtensilelite-host`), the already-scoped rocBLAS and hipBLASLt kernels (`lib/rocblas/library`, `lib/hipblaslt/library`) and `.kpack` device code, the LLVM runtime (plus dereferenced `libomp.so` when present for `libtensilelite-host`), and the architecture bitcode.
- **runtime** (`rocm-runtime`): `FROM ${FEDORA_RUNTIME_BASE}` (digest-pinned `fedora-minimal:45`) with `libgomp` and `openssl-libs`, copies `/slim` from `prune` into `/opt/rocm`, configures the dynamic linker (`/etc/ld.so.conf.d/rocm-therock.conf`), and verifies the shared-library closure with `ldd` across shipped libraries. Footprint: 0.85 GB (gfx1150) to 1.24 GB (four default targets).

The `build` and `runtime` stages are independent: both start from `fedora-minimal` and unpack the same SDK tarball, and `runtime` receives only the slim closure from `prune`. Both bases are scoped to `GPU_TARGETS`: the `build` stage's unpack `RUN` deletes every path under `lib/` (except `lib/llvm`), `.kpack/` or `share/miopen/` whose name carries a gfx arch outside `GPU_TARGETS` (Tensile files for rocBLAS, hipBLASLt and hipSPARSELt, `.kpack` device code, MIOpen per-arch libraries and databases), so the dropped bytes never reach a layer. The same `RUN` fails if a GPU target has no rocBLAS kernel files. Base images are tagged by ROCm version and GPU target set (`rocm-runtime:<ver>-<arch-tag>`, `rocm-build:<ver>-<arch-tag>`, with the arch tag being `GPU_TARGETS` joined by `-`), so bases for different target sets coexist, and both carry an `amd.gpu-targets` label with that set (a label, never an `ENV`: AGENTS.md §3.3). Downstream builds can read it with `podman inspect` instead of parsing the tag. The base build is the only one whose context is the repository root, because it bind-mounts the SDK tarball from `therock/dist`. Downstream container images compile `FROM rocm-build` and ship `FROM rocm-runtime` for the same target set:
- `engines/llamacpp/Containerfile.rocm`: Compiles in `rocm-build`, deploys binary into `rocm-runtime`.
- `engines/vllm/Containerfile.rocm`: Uses `rocm-build` for dependency closure analysis, deploys into `rocm-runtime`.
- `engines/lucebox/Containerfile.rocm`: Compiles native HIP binaries in `rocm-build`, deploys into `rocm-runtime`.

`engines/llamacpp/Containerfile.vulkan` is not on this lineage: it builds on Fedora and ships on `fedora-minimal` with Mesa and no ROCm. See [Backend Build Graph: ROCm, Vulkan and the NPU](backends.md).

## 2. Relocatable TheRock SDK Tree

Traditional ROCm distributions rely on host distribution packages (RPM or DEB repositories) that place files across `/opt/rocm-<version>`, `/usr/include`, and `/usr/lib64`. This structure creates tight coupling with host glibc versions and prevents multi-version side-by-side installations.

`bases/rocm/Containerfile` standardizes on AMD's portable, relocatable SDK distribution (TheRock):
- The entire SDK tree is unpacked into `/opt/rocm` from a self-contained tarball (`therock-dist-linux-<family>-<version>.tar.gz`).
- Dynamic linking paths within the SDK are self-contained through internal relative RPATHs and centralized in `/etc/ld.so.conf.d/rocm-therock.conf`.
- Target GPU architectures are pre-scoped by hardware family archives (`gfx120X-all`, `gfx110X-all`, `gfx1150`, `gfx1151`, `multiarch`). The family is derived from `GPU_TARGETS` (a mixed set, such as the default four-arch set, selects `multiarch`, 9.41 GiB on 10.2.0; single-family tarballs are 1.99 to 2.65 GiB), and the unpack `RUN` then drops per-arch kernel data outside `GPU_TARGETS`, so unneeded GPU machine code is excluded before layer ingestion.

## 3. Compiler versus Runtime Separation

High-performance inference servers require distinct environments during compilation and execution:

| Characteristic | `rocm-build` | `rocm-runtime` |
|---|---|---|
| **Primary Consumer** | Intermediate Docker build stages | Production edge servers, Kubernetes pods |
| **Installed Toolchains** | `amdclang++`, `gcc-c++`, `cmake`, `ninja`, `ccache` | Dynamic loader (`ld.so`), `libgomp`, `openssl-libs` |
| **ROCm Components** | Headers, `.cmake` files, static archives, full LLVM | Dynamic libraries (`.so`), bitcode, comgr |
| **Typical Image Size** | 9.5 GB to 12.2 GB | 0.85 GB to 1.24 GB |
| **Inference Server Utility** | Compiles C++ / HIP extensions, GGUF kernels | Executes compiled inference binaries |

By cleanly isolating the ~10 GB compilation toolchain from the runtime stage, production images eliminate attack surfaces, reduce container deployment transfer times, and adhere to strict registry size constraints.

## 4. Layer Caching and Build Graph Efficiency

The base lineage optimizes build execution across CI and local development environments:
1. **Shared Base Caching**: Because `rocm-runtime` and `rocm-build` are built and tagged independently of the servers, multiple downstream server builds reuse the pre-built bases without re-extracting the SDK tarball. The tarball is fetched once into a local directory by `make rocm/fetch`.
2. **Deterministic CCache**: `rocm-build` configures a shared ccache volume mount (`/ccache`) with a 10 GB limit, accelerating subsequent compilations of `llama.cpp` and `lucebox`.
3. **Downstream Multi-Stage Decoupling**: Modifications to downstream runtime arguments (such as server ports or entrypoints) invalidate only the final serving stage layer, leaving the compilation cache intact.

## 5. ABI Consistency Across Server Builds

Binary compatibility between compiled binaries and runtime libraries is guaranteed by construction:
- The `build` and `runtime` stages start from the identical digest-pinned base distribution image (`FEDORA_RUNTIME_BASE`, `fedora-minimal:45`).
- Host glibc and libstdc++ symbols are identical between the compilation environment and execution environment.
- On TheRock 10.x, `librocblas.so` has no embedded device code and loads `../.kpack/blas_lib_<arch>.kpack` (`/opt/rocm/.kpack`) at runtime, so the runtime base ships `.kpack` for `GPU_TARGETS`; without it rocBLAS-only kernels fail with `hipErrorInvalidKernelFile`.
- The runtime stage consumes shared libraries copied from the same SDK tree as the build stage (via `prune`), and both are built from one tarball for the same ROCm version and target set. There is no drift between header definitions in `rocm-build` and symbol definitions in `rocm-runtime`.

## 6. Architectural Decision Records

Specific load-bearing design decisions governing the base lineage are documented in the following ADRs:
- [ADR 0001: Retention of rocm-comgr on RDNA4 (gfx1201)](../adr/0001-comgr-retention-gfx1201.md)
- [ADR 0002: Scope rocBLAS Kernels Before the Shipped Layer](../adr/0002-single-layer-rocblas-prune.md)
- [ADR 0003: Absolute Prohibition of Stripping ROCm Shared Libraries](../adr/0003-forbid-elf-stripping-64k-pages.md)
