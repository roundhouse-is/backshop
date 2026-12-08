---
type: Guide
title: Standalone Portable Bundle Extraction
description: Extracting and distributing self-contained, container-free ROCm and llama.cpp runtime bundles using scripts/portable-tarball.sh.
status: stable
tags: [rocm, portable, tarball, llamacpp, patchelf]
---

# Standalone Portable Bundle Extraction

This guide details how to extract and distribute self-contained, standalone runtime bundles from the ROCm llama.cpp images using the `make portable-tarball` workflow (`scripts/portable-tarball.sh`).

Portable bundles apply to the llama.cpp images only (`llamacpp`, binaries in `/usr/local/bin`). They allow deploying accelerated inference binaries (`llama-server`, `llama-cli`, `llama-perplexity`, and `llama-quantize` by default) on bare-metal or virtualized Linux hosts without installing Docker, Podman, or host-level ROCm RPM/Debian packages.

---

## 1. Architectural Motivation

Deploying containerized workloads on edge servers, air-gapped environments, or stripped host OS installations introduces several operational friction points:
1. **Container Engine Overhead:** Edge appliances may lack rootless Podman or Docker daemon installations.
2. **Userspace vs Driver Drift:** Host ROCm packages frequently conflict with specific kernel driver versions (`amdgpu` and `amdkfd`).
3. **Reproducibility:** A standalone bundle encapsulates the compiled binary, exact Git provenance SHA, and the complete ROCm shared library closure into a single versioned tarball (~432 MB compressed in a validated build).

---

## 2. Extraction Pipeline (`scripts/portable-tarball.sh`)

The extraction pipeline runs entirely through container inspection and throwaway utility containers. **No GPU is accessed or required on the extraction system**, allowing portable bundles to be generated in standard CPU CI builders.

```mermaid
flowchart LR
    S["Source image<br/>llamacpp"] --> E["1. Extraction<br/>podman create + podman cp, no GPU"]
    E --> P["2. RPATH patching<br/>throwaway fedora-minimal + patchelf"]
    P --> V1["3a. Pass 1: clean fedora-minimal<br/>no 'not found' dependencies"]
    V1 --> V2["3b. Pass 2: rocm-runtime base<br/>bundled libraries resolve from the bundle"]
    V2 --> D["4. Distribution<br/>dist/*.tar.gz + .sha256"]
```

1. **Extraction** copies `/usr/local/bin/{llama-server,llama-cli,llama-perplexity,llama-quantize}`, `/etc/llamacpp-build-sha` (provenance), `$ROCM_PATH/lib` (the ROCm runtime closure) and `$ROCM_PATH/.kpack` (rocBLAS device code, when the SDK has it).
2. **RPATH patching** injects a legacy `DT_RPATH` with `$ORIGIN`-relative paths.
3. **Verification** runs pass 1 in a clean fedora-minimal (every dependency resolves) and pass 2 in the matching rocm-runtime base (every bundled library resolves from the bundle). Pass 2 is skipped when that image is not built.
4. **Distribution** writes the tarball and its SHA256 checksum to `dist/`.

### Step 1: Headless Extraction via `podman create`
The script initializes a non-running container instance using `podman create`. This avoids the permissions, device node (`/dev/kfd`), and GPU requirements of `podman run`:

```sh
cid=$(podman create "$SRC_IMG")
podman cp "$cid:/usr/local/bin/llama-server" "$stage/llama-server"
podman cp "$cid:/usr/local/bin/llama-cli" "$stage/llama-cli"
podman cp "$cid:/usr/local/bin/llama-perplexity" "$stage/llama-perplexity"
podman cp "$cid:/usr/local/bin/llama-quantize" "$stage/llama-quantize"
podman cp "$cid:/etc/llamacpp-build-sha" "$stage/llamacpp-build-sha"
podman cp "$cid:$rocm_path/lib" "$stage/lib"
podman cp "$cid:$rocm_path/.kpack" "$stage/.kpack"   # skipped on SDKs without .kpack
podman rm -f "$cid"
```

Binaries missing from the image are skipped with a message; the script fails only if none are found. The default list is `PORTABLE_BINARIES` (recipes can override it with `RECIPE_PORTABLE_BINS`). The copied `$rocm_path/lib` tree includes the full runtime closure: `libamdhip64`, `librocblas`, `libhipblas`, `libhipblaslt`, their arch-scoped Tensile kernel libraries (`rocblas/library`, `hipblaslt/library`), `libhsa-runtime64`, `libamd_comgr`, `librocsolver`, `librocroller`, LLVM/Clang runtime dependencies, and `rocm_sysdeps` compatibility shims. On TheRock 10.x, `librocblas.so` carries no device code and loads `../.kpack/blas_lib_<arch>.kpack` relative to `lib/`, so the bundle copies `.kpack` next to `lib/`; without it rocBLAS-only kernels fail with `hipErrorInvalidKernelFile`. Older SDKs without `.kpack` are handled by skipping it.

### Step 2: RUNPATH Patching with `patchelf --force-rpath`
To make binaries and shared objects relocatable, their library search paths must resolve relative to their filesystem location (`$ORIGIN`).

Patching is executed inside a clean `fedora-minimal` container using a staged helper script:

```sh
# Set RPATH on server binaries
patchelf --force-rpath --set-rpath \
  '$ORIGIN/lib:$ORIGIN/lib/llvm/lib:$ORIGIN/lib/rocm_sysdeps/lib' "$f"

# Set RPATH on top-level ROCm shared libraries
patchelf --force-rpath --set-rpath \
  '$ORIGIN:$ORIGIN/llvm/lib:$ORIGIN/rocm_sysdeps/lib' "$f"

# Set RPATH on nested LLVM runtime libraries
patchelf --force-rpath --set-rpath \
  '$ORIGIN:$ORIGIN/..:$ORIGIN/../../rocm_sysdeps/lib' "$f"

# Set RPATH on system dependency shims
patchelf --force-rpath --set-rpath \
  '$ORIGIN:$ORIGIN/..:$ORIGIN/../../llvm/lib' "$f"
```

#### Why `DT_RPATH` is Used Instead of `DT_RUNPATH`:
Under the ELF specification, the dynamic linker evaluates search paths in the following priority order:
1. `DT_RPATH` (Legacy tag)
2. `LD_LIBRARY_PATH` (Environment variable)
3. `DT_RUNPATH` (Modern default tag)

If `DT_RUNPATH` were used, a host system defining `LD_LIBRARY_PATH=/opt/rocm/lib` would cause the loader to prioritize the host's libraries over the bundle's bundled libraries. Using `--force-rpath` writes `DT_RPATH`, ensuring that `$ORIGIN` always takes precedence over host environment variables. This prevents library pollution and silent ABI mismatch faults.

### Step 3: Dual-Pass Portability Verification
Before bundling, the extracted files are subjected to two automated verification passes:

1. **Pass 1 (Closure Completeness):**
   Executes `ldd` against the binaries in a throwaway `fedora-minimal` container containing zero ROCm packages. (Standard Linux `libgomp` is installed to reflect standard host environments).
   ```sh
   env -i ldd llama-server
   ```
   If any ROCm dependency reports `not found`, the pipeline fails immediately.
2. **Pass 2 (Bundle Leak Check):**
   Runs the same check inside `LEAK_CHECK_IMG`, which defaults to the matching `localhost/rocm-runtime:<ver>-<arch>` base. That image carries ROCm in `/opt/rocm/lib` on the `ld.so` path. For every library the bundle carries, `ldd` must resolve it to a path inside the bundle; a library resolved from the image's own ROCm is reported as a leak and fails the run. This verifies that `DT_RPATH` overrides the system library path. ROCm is not installed at `/lib64` in these images. Pass 2 is skipped with a message when `LEAK_CHECK_IMG` is not built locally (pass 1 still runs).

### Step 4: Tarball Packaging and Provenance
The verified directory is packaged and checksummed:
```
dist/llamacpp-rocm-therock-<rocm-version>-<sha12>-<ARCH_TAG>-portable.tar.gz
dist/llamacpp-rocm-therock-<rocm-version>-<sha12>-<ARCH_TAG>-portable.tar.gz.sha256
```
The filename embeds:
- The ROCm SDK release version, from the image label `org.opencontainers.image.version` (for example `10.1.0a20260822`).
- The 12-character upstream Git commit SHA of the binary, from `/etc/llamacpp-build-sha`.
- The GPU target set (`ARCH_TAG`, for example `gfx1201` or `gfx1100-gfx1150-gfx1151-gfx1201`).

---

## 3. Operator Workflow: Building Portable Bundles

### Prerequisites
- Podman installed on the build machine.
- A built llama.cpp image. `make portable-tarball` takes the source image from `PORTABLE_SRC_IMG`, which defaults to the image name computed from `REF`, `GPU_TARGETS`, `VARIANT`, and `ROCM_VERSION`, so pass the same values used for the build. There is no `:latest` tag.

### Invocations
```sh
# Build, then extract with the same variables
make llamacpp REF=master GPU_TARGETS=gfx1201
make portable-tarball REF=master GPU_TARGETS=gfx1201

# Bench variant: VARIANT must match the build
make llamacpp VARIANT=bench GPU_TARGETS=gfx1201
make portable-tarball VARIANT=bench GPU_TARGETS=gfx1201

# Explicit source image
make portable-tarball PORTABLE_SRC_IMG=localhost/llamacpp:rocm<ver>-gfx1201-master

# Explicit pass 2 image
make portable-tarball REF=master GPU_TARGETS=gfx1201 \
  LEAK_CHECK_IMG=localhost/rocm-runtime:<ver>-gfx1201
```

---

## 4. Deploying and Running on Target Hosts

### Target Host Requirements
1. A Linux kernel with the `amdgpu` driver loaded and active `/dev/kfd` and `/dev/dri/renderD*` device nodes.
2. User account added to the `video` and `render` groups:
   ```sh
   sudo usermod -aG video,render $USER
   ```
3. Host glibc and OpenMP (`libgomp.so.1`, standard on Fedora, RHEL, Ubuntu, and Debian).
4. No container engine or system ROCm packages required.

### Execution Example
```sh
# 1. Unpack bundle
mkdir -p /opt/llama-server
tar -xzf llamacpp-rocm-therock-*-portable.tar.gz -C /opt/llama-server
cd /opt/llama-server

# 2. Verify self-contained linking on bare metal
ldd ./llama-server

# 3. Launch inference server directly on the host
./llama-server \
  -m /models/Qwen2.5-7B-Instruct-Q4_K_M.gguf \
  -ngl 99 \
  --flash-attn on \
  --host 127.0.0.1 \
  --port 8080
```

---

## 5. Related Guides

- [Runtime Performance Tuning Guide](runtime-tuning.md)
- [Container Footprint & Layer Pruning Guide](footprint-pruning.md)
