---
type: Decision
title: "ADR 0008: backshop, a Vendor-Neutral Build of Engine Images"
description: Rename the project to backshop and restructure it by inference engine, with vendor-specific bases and version pins beside them, so the name and layout describe what it builds rather than whose hardware it runs on.
status: stable
tags: [adr, scope, layout, vendor-neutral, rename, engines, backshop]
---

# ADR 0008: backshop, a Vendor-Neutral Build of Engine Images

## Context

The project started as AMD GPU enablement: ROCm and Vulkan images for RDNA. It has outgrown that
framing. The Vulkan llama.cpp image carries no ROCm and runs on any Vulkan GPU ([ADR
0006](0006-vulkan-backend-and-amd-enablement-scope.md)), the FastFlowLM image carries no GPU code at
all ([ADR 0007](0007-fastflowlm-npu-image.md)), and a CPU llama.cpp image already exists outside this
repository. NVIDIA is planned. The repository builds inference engines for whatever hardware they run
on, and its name and layout said otherwise.

Two practical costs came with the old shape. Everything sat at the repository root behind a
`Containerfile.<thing>` naming scheme, so an engine, its backends and the shared SDK base were
indistinguishable at a glance. And a single 666-line `Makefile` plus one `versions.mk` held every
engine's configuration, so a change to one engine meant reading all of them.

## Decision

1. **Name.** The project is `backshop`. On a railway the backshop is the heavy repair shop behind the
   roundhouse where locomotives are built and overhauled, and the roundhouse is where they run.
   Roundhouse runs engines; backshop builds them.
2. **Scope.** AMD is first class today; the layout leaves room for additional vendors when needed.
3. **Layout by engine.** `engines/<engine>/` holds one Containerfile per backend it supports, named
   for the backend: `engines/llamacpp/Containerfile.rocm` and `Containerfile.vulkan`,
   `engines/vllm/Containerfile.rocm`, `engines/lucebox/Containerfile.rocm`,
   `engines/flm/Containerfile.npu`. `bases/rocm/Containerfile` is the shared ROCm SDK lineage
   ([ADR 0002](0002-single-layer-rocblas-prune.md)); it is the only base that more than one engine
   shares, so no `bases/vulkan` or `bases/xdna` exists.
4. **Build system by concern.** The top-level `Makefile` is an entry point that includes
   `versions/` then `mk/`: `mk/common.mk` (tags, run, SBOM, housekeeping), `mk/bases.mk`,
   `mk/recipes.mk`, `mk/bench.mk`, `mk/runtime.mk`, and one self-contained
   `engines/<engine>/<engine>.mk` per engine. Version pins split by lineage into
   `versions/common.mk` (Fedora bases, Mesa) and `versions/amd.mk` (ROCm SDK, torch lines, GPU
   targets, XDNA pins). The include-order contract of
   [the version matrix](../reference/matrix-and-tags.md) still holds: the pins are parsed before
   anything that derives from them.
5. **Image names do not change.** `localhost/llamacpp:...`, `localhost/vllm:...`,
   `localhost/pytorch:...`, `localhost/lucebox:...`, `localhost/flm:...`,
   `localhost/rocm-build:...`, `localhost/rocm-runtime:...` stay exactly as they were, as does the
   portable bundle's `llamacpp-rocm-therock-<rocm>-<sha12>-<arch>-portable` name. Nothing pushes to a
   registry, Roundhouse selects images by hardware key, and the repository name is not part of an
   image tag.
6. **Every make target keeps its name and arguments.** `make llamacpp REF=... BACKEND=rocm|vulkan`,
   `bases`, `rocm-build`, `rocm-runtime`, `rocm-fetch`, `flm`, `vllm`, `lucebox`, `recipe/*`,
   `portable-tarball`, `bench/ab`, `bench/npu`, `sbom`, `run`, `vllm-run`, `lucebox-run`, `shell`,
   `check`, `test` and the `rocm/build` style aliases behave as before. The one
   exception is `recipe/lucebox`, which decision 8 replaces with a first-class
   `make lucebox`.
7. **Engines own their build inputs.** Each engine directory holds its
   Containerfile, its build graph and the assets the build reads (vLLM's
   `torch-stack.sh` and `vllm-check.py`, lucebox's patch script), and is the
   build context, so `podman build --file engines/<e>/Containerfile.<backend>
   engines/<e>` works without Make. `IMAGE_REGISTRY` (default `localhost`)
   retags every image in one place.
8. **Lucebox graduates from recipe to engine.** It was a `recipes/*.mk` spec dispatched into a
   generic target. It now has `engines/lucebox/`, its Containerfile, its pin file and its patch
   scripts. `make lucebox` is a first-class target; the recipe format remains for forks that dispatch
   into an engine (`rocmfpx`, `halobox`, `vllm-radiance`).
9. **Loom is a placeholder.** `engines/loom/` is created for the Roundhouse Loom work. This change
   adds the directory and its README, and no code.

## Consequences

- Documentation, CI descriptions and the contributor contract (`AGENTS.md`) name the new paths. The
  load-bearing build invariants are untouched; their section numbers stay.
- `make recipes` lists three recipes, not four, because `lucebox` is no longer one of them.
- Every engine builds standalone from its own directory, so a downstream
  Containerfile can `FROM` a base or an engine image and add its own layer
  without the repository's make graph.
- A later vendor adds `engines/` entries and, if the vendor shares a base across engines,
  `bases/<vendor>/`. No engine Containerfile contains another vendor's code.

## What does not change

- Every invariant in `AGENTS.md` §3, including comgr retention, kernel-data scoping in the SDK unpack
  layer, the no-`GPU_TARGETS`-as-`ENV` rule, the strip prohibition, `torch_shm_manager`, and the
  wheel reassertion.
- The tag grammar, the release-line selection and the SDK family derivation described in
  [the version matrix](../reference/matrix-and-tags.md).
- The release process: CI builds images and publishes portable tarballs and SBOMs; it pushes no
  images to a registry.
