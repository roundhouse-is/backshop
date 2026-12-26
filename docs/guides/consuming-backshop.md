---
type: Guide
title: Consuming backshop Images and Extending the Build
description: How a downstream repository builds FROM the backshop bases or engine images, and how to add an engine, a vendor or a fork without disturbing the shared build graph.
status: stable
tags: [guide, consuming, downstream, engines, bases, registry, extension]
---

# Consuming backshop Images and Extending the Build

This guide is the contract for anyone building on top of this repository: a downstream media-engine project that layers whisper or Kokoro onto these images, a fork with its own kernel patches, or a new vendor added once there is hardware to test on.

---

## 1. Consuming an image

Every image is named `<registry>/<engine>:<tag>`. The registry defaults to `localhost`; set `IMAGE_REGISTRY` to retag every image at once:

```sh
make llamacpp REF=master GPU_TARGETS=gfx1201 IMAGE_REGISTRY=registry.example
# registry.example/llamacpp:rocm10.2.0-gfx1201-master
```

The tag encodes the lineage and what the image was built from (see [Version Matrix & Container Tag Specification](../reference/matrix-and-tags.md)):

| Engine | Tag carries |
|---|---|
| `llamacpp` | `rocm<ver>-<arch>` or `vulkan-mesa<mesa>`, the fork (if any), the ref, `-bench` if the bench variant |
| `sdcpp` | `rocm<ver>-<arch>` or `vulkan-mesa<mesa>`, the fork (if any), and `SDCPP_REF` |
| `audiocpp` | `rocm<ver>-<arch>` or `vulkan-mesa<mesa>`, the fork (if any), and `AUDIOCPP_REF` |
| `vllm` / `pytorch` | `rocm<ver>-<arch>`, the fork and ref, or `-vllm0.26` |
| `lucebox` | the source commit, the targets, the fork if any, `-bsa` if enabled |
| `flm` | `<flm-ver>-hrx<hrx-ver>` (default) or `<flm-ver>-xrt<xrt-ver>` (`FLM_RUNTIME=xrt`) |
| `loom` | `rocm-<loom-ver>` or `vulkan-mesa<mesa>-<loom-ver>`, `-import` for the `loom-fetch` variant |

A downstream image starts `FROM` the image for its hardware:

```dockerfile
# Build the extra binary in your own stage, then add it to the image.
FROM registry.fedoraproject.org/fedora:45 AS build
RUN dnf -y install gcc-c++ cmake && dnf clean all
COPY . /src
RUN cmake -S /src -B /src/build && cmake --build /src/build

FROM localhost/llamacpp:rocm10.2.0-gfx1201-master
COPY --from=build /src/build/whisper-server /usr/local/bin/
ENTRYPOINT ["/usr/local/bin/whisper-server"]
```

In a production manifest, pin by digest. A tag is rebuilt when its inputs move; a digest is not:

```dockerfile
FROM localhost/llamacpp@sha256:<digest>
```

For the exact digest of an image you built:

```sh
podman inspect --format '{{.Digest}}' localhost/llamacpp:rocm10.2.0-gfx1201-master
```

---

## 2. Consuming a base

The ROCm engines are thin. If you are building a ROCm application, start from the same bases they use rather than a full engine image:

| Base | Use it to |
|---|---|
| `localhost/rocm-build:<ver>-<arch>` | compile against the ROCm SDK (headers, `amdclang++`, CMake configs, the host toolchain) |
| `localhost/rocm-runtime:<ver>-<arch>` | ship: the slim runtime closure, including comgr, rocBLAS/hipBLASLt Tensile kernels, and `.kpack` device code for the targeted GPUs |
| `localhost/pytorch:rocm<ver>-<arch>` | ship Python/PyTorch workloads on the de-vendored torch stack and Triton JIT runtime (built via `make pytorch` or `make vllm WITH_VLLM=0`, venv at `/opt/pytorch-venv`) |

```dockerfile
ARG BUILD_IMAGE=localhost/rocm-build:10.2.0-gfx1201
ARG RUNTIME_IMAGE=localhost/rocm-runtime:10.2.0-gfx1201

FROM ${BUILD_IMAGE} AS build
COPY . /src
RUN cd /src && cmake -B build -G Ninja -DCMAKE_HIP_ARCHITECTURES=gfx1201 && cmake --build build

FROM ${RUNTIME_IMAGE}
COPY --from=build /src/build/app /usr/local/bin/app
```

Two rules make that work:

- **Build on the base for the same `GPU_TARGETS`.** The runtime ships rocBLAS and hipBLASLt kernels for exactly the targets in its tag. A mismatch fails at the first kernel dispatch, not at build time.
- **Do not remove comgr, and do not strip.** `libamd_comgr.so` is load-bearing for HIP device enumeration on RDNA4, and ROCm libraries are linked 64K page-aligned, which `strip` destroys. Both are recorded in [ADR 0001](../adr/0001-comgr-retention-gfx1201.md) and [ADR 0003](../adr/0003-forbid-elf-stripping-64k-pages.md).

For Python/PyTorch workloads (such as Kokoro, Whisper, or custom PyTorch services), build `make pytorch GPU_TARGETS=gfx1201` and layer your packages onto `/opt/pytorch-venv`:

```dockerfile
FROM localhost/pytorch:rocm10.2.0-gfx1201
RUN /opt/pytorch-venv/bin/pip install --no-cache-dir your-package
ENTRYPOINT ["/opt/pytorch-venv/bin/python", "-m", "your_service"]
```

The base tag is a parseable contract, and so is the label. Both bases carry `amd.gpu-targets`:

```sh
podman inspect --format '{{index .Config.Labels "amd.gpu-targets"}}' \
  localhost/rocm-runtime:10.2.0-gfx1201
# gfx1201
```

It is a label, never an `ENV`: an inherited `GPU_TARGETS=...` environment variable would shadow a downstream `ARG` of the same name, which is the trap recorded in `AGENTS.md` §3.3.

---

## 3. Building without make

Each engine directory is its own build context and holds the files its build reads, so the same image can be built directly:

```sh
make bases                                        # once: rocm-build and rocm-runtime
podman build --file engines/llamacpp/Containerfile.rocm \
  --build-arg BUILD_IMAGE=localhost/rocm-build:10.2.0-gfx1201 \
  --build-arg RUNTIME_IMAGE=localhost/rocm-runtime:10.2.0-gfx1201 \
  --build-arg GPU_TARGETS=gfx1201 \
  --build-arg LLAMACPP_REPO=ggml-org/llama.cpp \
  --build-arg LLAMACPP_REF=master \
  engines/llamacpp
```

Make remains the supported entry point, because it resolves every pin, the SDK tarball, the ref's commit for `CACHEBUST`, and the dependency order between the bases and the engines. The direct form exists so a Compose file, a CI job elsewhere, or a `FROM`-style downstream build does not need the repository's make graph.

The one build that keeps the repository root as its context is `make bases`: it bind-mounts the SDK tarball from `therock/dist`, and the root `.containerignore` keeps the rest of the tree out of that context.

---

## 4. Adding an engine

An engine is one directory plus one line. Take `loom` as the shape:

```
engines/loom/
├── Containerfile.rocm      the build (or Containerfile.vulkan / .npu / .cuda)
├── loom.mk                 its pins, variables, targets, .PHONY and CLEAN_REPOS
└── .containerignore        what the build never reads
```

1. **The Containerfile.** Multi-stage, `FROM ${BUILD_IMAGE}` for compiling and `FROM ${RUNTIME_IMAGE}` for shipping, no pin defaults inside. Real pins live in `versions/`, and the file must stay buildable from its own directory.
2. **The build file.** Engine variables, targets, a `.PHONY` line for its own targets, and `CLEAN_REPOS += <image repo>` so `make clean-images` knows about it. Keep its build args `BUILD_IMAGE` and `RUNTIME_IMAGE`, and pass `--file engines/<e>/Containerfile.<backend> engines/<e>`.
3. **Registration.** One `include engines/<e>/<e>.mk` line in the top-level `Makefile`, in the order `make help` should print. If the engine has a benchmark that compares it with another engine, put it in `mk/bench.mk`, not in either engine's file.
4. **Pins.** ROCm or torch pins go to `versions/amd.mk`; anything vendor-neutral (a Fedora base, a Mesa build) goes to `versions/common.mk`. The Containerfile must never carry a default.
5. **The gate.** Add the engine to `tests/make-matrix.sh`: its tag, its `--file` and context, and its build args. Add a `docs/architecture/` page or a section, and a `docs/log.md` entry.

`engines/loom/` implements this layout with `Containerfile.rocm` (AMD GPU via bundled `libamdf`), `Containerfile.vulkan` (Koji-pinned Mesa RADV), `loom.mk`, `.containerignore`, and `README.md`.

---

## 5. Adding a vendor

The layout leaves room for a second vendor without touching an existing engine:

```
bases/<vendor>/Containerfile        the shared base for that vendor's engines
versions/<vendor>.mk                that vendor's pins
engines/<engine>/Containerfile.<vendor>
```

Rules, in the order they bite:

- **A base only if engines share it.** `bases/vulkan` and `bases/xdna` do not exist because those images have no shared stage. Do not create a base that one engine uses.
- **Vendor pins do not leak into `versions/amd.mk`.** A new `versions/<vendor>.mk` is included after `versions/common.mk` and before the engine files, and the include order is recorded in `docs/reference/matrix-and-tags.md`.
- **The engine file names its backend.** `Containerfile.cuda` next to `Containerfile.rocm`, never a switch inside one file.

---

## 6. Adding a fork

If the change is "the same engine, different source", do not add an engine. Add a recipe; it dispatches into the existing engine and reuses its cached layers:

```makefile
# recipes/myfork.mk
# Description: my llama.cpp fork with a patched attention kernel
RECIPE_LINEAGE := llamacpp
RECIPE_REPO    := owner/fork
RECIPE_REF     ?= main
```

```sh
make recipe/myfork
# Or maintain the recipe in your own repo (with backshop as a checkout/submodule):
make -C backshop recipe RECIPE="$(pwd)/myfork.mk"
make -C backshop recipe/myfork RECIPES_DIR="$(pwd)/recipes"
```

The format and GitHub Action (`uses: roundhouse-is/backshop@main` with `recipe: ./recipes/myfork.mk`) are specified in [Engine Recipe Specification & System](recipe-specification.md). A fork that needs its own Containerfile, its own stages or its own runtime packages is an engine instead: that is what `lucebox` did, and [ADR 0008](../adr/0008-backshop-layout-by-engine.md) records it.

---

## 7. What downstream builds must not do

- **Do not re-declare `GPU_TARGETS` as `ENV` in a stage your downstream images inherit from.** It shadows `ARG` in every later stage.
- **Do not strip ROCm libraries** or delete `libamd_comgr.so`.
- **Do not copy pins into your Containerfile.** Pass them as build args from `versions/`, so a version bump is one edit and every consumer follows.
- **Do not depend on the repository root as a build context.** Engine contexts are their own directories; only `make bases` uses the root, for the tarball bind mount.
