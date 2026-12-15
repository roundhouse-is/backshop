---
type: Guide
title: Engine Recipe Specification & System
description: Declarative recipe system for building community forks and specialized inference runtimes without Makefile bloat.
status: stable
tags: [guide, recipes, forks, llamacpp, vllm, build-system]
---

# Engine Recipe Specification & System

This guide specifies the declarative recipe system used to configure, build, and distribute specialized community forks of **llama.cpp** and **vLLM** on the shared ROCm SDK base lineage.

---

## 1. Architectural Motivation

As specialized ROCm microarchitectures emerge (such as AMD Strix Halo `gfx1151` and R9700 `gfx1201`), hardware-specific forks proliferate rapidly:

- Kernel retiling forks (e.g. `halo-box/strix-llama.cpp` for MMQ prefill on Strix Halo).
- Low-bit quantization forks (e.g. `charlie12345/ROCmFPX` for ROCmFP4 and ROCmFP2 formats).
- Architecture-tuned inference branches (e.g. `magiccodingman/vllm-radiance` for native FP8 WMMA).

Hardcoding every fork into the top-level `Makefile` creates target sprawl. Conversely, requiring operators to remember lengthy CLI invocations with multiple `--build-arg` flags is error-prone.

The recipe system solves this by introducing modular recipe files in `recipes/` that capture exact git coordinates, CMake flags, and architecture targets while delegating compilation to the existing layer-cached Containerfile build stages.

---

## 2. Recipe File Format (`recipes/<name>.mk`)

Recipes are defined as lightweight GNU Make snippets placed in `recipes/<name>.mk`. They define the build delta relative to the shared base lineages (`llamacpp` or `vllm`).

### Recipe Schema Variables

| Variable | Description | Required | Example |
|---|---|---|---|
| `# Description:` | Human-readable summary displayed in `make recipes` | Yes | `# Description: Low-bit FP4/FP2 GGUF formats` |
| `RECIPE_LINEAGE` | Base engine lineage (`llamacpp` or `vllm`) | Yes | `llamacpp` |
| `RECIPE_REPO` | GitHub `owner/repo` shorthand or any git URL | Yes | `charlie12345/ROCmFPX` |
| `RECIPE_REF` | Default git branch, tag, or commit SHA | Yes | `main` |
| `RECIPE_GPU_TARGETS` | Default semicolon-separated AMD architectures | Yes for ROCm, no for `RECIPE_BACKEND := vulkan` (a Vulkan image carries no per-arch code) | `gfx1100;gfx1150;gfx1151;gfx1201` |
| `RECIPE_BACKEND` | llama.cpp backend the recipe builds on; `rocm` (the default) or `vulkan`. vLLM recipes are always ROCm | No | `rocm` |
| `RECIPE_EXTRA_CMAKE` | Additional CMake configure options (llama.cpp only) | No | `-DGGML_HIP_FORCE_MMQ=ON` |
| `RECIPE_PORTABLE_BINS` | Binaries the fork needs in a portable bundle. `make recipe/<name>` builds the image only; pass the list to a separate `make portable-tarball PORTABLE_BINARIES='...'` | No | `llama-server llama-cli llama-quantize` |

### Caller Overrides

`make recipe/<name>` dispatches into the engine with the recipe's values, except where the caller set one. The caller wins for:

- `REF`, in both lineages. It is passed as the llama.cpp `REF` and as the vLLM `VLLM_REF`, so `make recipe/vllm-radiance REF=my-branch` compiles that branch. A command-line `VLLM_REF` takes precedence over `REF`.
- `GPU_TARGETS`, from the command line or the environment. The recipe's `RECIPE_GPU_TARGETS` applies only when the caller left it at the default.
- `LLAMA_EXTRA_CMAKE_ARGS`. A command-line value replaces `RECIPE_EXTRA_CMAKE` instead of being overridden by it.

`RECIPE_BACKEND` selects the llama.cpp backend. The current recipes are HIP forks, so it is omitted and defaults to `rocm`; a Vulkan fork sets `RECIPE_BACKEND := vulkan`, which builds `engines/llamacpp/Containerfile.vulkan` with the recipe's ref and CMake options and without `GPU_TARGETS` device code.

---

## 3. Example Recipes

### llama.cpp Fork: `recipes/rocmfpx.mk`

```makefile
# Description: Low-bit FP4/FP2 GGUF formats and MTP for AMD RDNA/CDNA
RECIPE_LINEAGE       := llamacpp
RECIPE_REPO          := charlie12345/ROCmFPX
RECIPE_REF           ?= main
RECIPE_GPU_TARGETS   ?= gfx1100;gfx1150;gfx1151;gfx1201
RECIPE_EXTRA_CMAKE   ?= -DGGML_HIP_FORCE_MMQ=ON
RECIPE_PORTABLE_BINS ?= llama-server llama-cli llama-perplexity llama-quantize
```

### llama.cpp Fork: `recipes/halobox.mk`

```makefile
# Description: Strix Halo (gfx1151) MMQ prefill retiling and Wave32 register pressure fix
RECIPE_LINEAGE       := llamacpp
RECIPE_REPO          := halo-box/strix-llama.cpp
RECIPE_REF           ?= master
RECIPE_GPU_TARGETS   ?= gfx1151
RECIPE_EXTRA_CMAKE   ?=
RECIPE_PORTABLE_BINS ?= llama-server llama-cli llama-perplexity
```

### vLLM Fork: `recipes/vllm-radiance.mk`

```makefile
# Description: Native FP8 WMMA kernel execution on R9700 (gfx1201) discrete GPU
RECIPE_LINEAGE       := vllm
RECIPE_REPO          := magiccodingman/vllm-radiance
RECIPE_REF           ?= main
RECIPE_GPU_TARGETS   ?= gfx1201
RECIPE_EXTRA_CMAKE   ?=
RECIPE_PORTABLE_BINS ?=
```

---

## 4. Operator CLI Workflow

Target components use `/` separators to define operations:

```bash
# List all discovered recipes with descriptions
make recipes

# Bases are per GPU target set, so build bases for the recipe's targets first
# (for example `make rocm/fetch bases GPU_TARGETS=gfx1151` before halobox).
# A missing base fails with the exact command to run.

# Build an engine recipe with default recipe parameters
make recipe/rocmfpx

# Build an engine recipe overriding GPU target architectures
make recipe/rocmfpx GPU_TARGETS=gfx1151

# Build an engine recipe overriding git ref (llama.cpp and vLLM lineages)
make recipe/halobox REF=my-experimental-branch
make recipe/vllm-radiance REF=my-rocm-branch

# Replace the recipe's CMake options instead of adding to them
make recipe/rocmfpx LLAMA_EXTRA_CMAKE_ARGS='-DGGML_HIP_FORCE_MMQ=OFF'

# Maintain recipes in an external repository (e.g. with backshop as a submodule)
make -C backshop recipes RECIPES_DIR="$(pwd)/recipes"
make -C backshop recipe/myfork RECIPES_DIR="$(pwd)/recipes"
make -C backshop recipe RECIPE="$(pwd)/myfork.mk"
```

### GitHub Actions (`roundhouse-is/backshop`)

External repositories can build their own `.mk` recipe in CI using the composite action at the repository root (`action.yml`):

```yaml
jobs:
  build:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      packages: write
    steps:
      - uses: actions/checkout@v4
      - uses: roundhouse-is/backshop@main
        id: build
        with:
          recipe: ./recipes/myfork.mk
          image-registry: ghcr.io/roundhouse-is
          base-registry: ghcr.io/roundhouse-is
          sbom: 'true'
      - name: Log in to GHCR
        uses: redhat-actions/podman-login@v1
        with:
          registry: ghcr.io
          username: ${{ github.actor }}
          password: ${{ secrets.GITHUB_TOKEN }}
      - name: Push image
        uses: redhat-actions/push-to-registry@v2
        with:
          image: ${{ steps.build.outputs.image }}
          tags: ''
```

When `base-registry` has prebuilt `rocm-build` and `rocm-runtime` bases for the target set, the action pulls them directly; otherwise it falls back to `make rocm-fetch bases`.

---

## 5. Adding a New Recipe

To add a new community fork or experimental engine:

1. Create `recipes/<engine-name>.mk`.
2. Add a one-line comment `# Description: <summary>` on line 1.
3. Set `RECIPE_LINEAGE` to either `llamacpp` or `vllm`.
4. Define repository coordinates, default branch, and target GPU architectures.
5. Set `RECIPE_BACKEND` only for a Vulkan llama.cpp fork; leave it out for HIP forks.
6. Verify the recipe listing with `make recipes`.
7. Run `make -n recipe/<engine-name>` to dry-run the build execution.
