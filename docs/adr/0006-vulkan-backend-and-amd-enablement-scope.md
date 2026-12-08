---
type: Decision
title: "ADR 0006: Vulkan Backend and AMD Enablement Scope"
description: Broaden the project from ROCm-only to AMD GPU enablement for RDNA, adding Vulkan (Mesa RADV) llama.cpp build and serve images beside the ROCm lineage, which stays unchanged.
status: stable
tags: [adr, scope, vulkan, mesa, radv, llamacpp, gfx1151]
---

# ADR 0006: Vulkan Backend and AMD Enablement Scope

## Context

The project began as ROCm images: every engine compiles on `rocm-build` and ships on `rocm-runtime`, and every invariant in `AGENTS.md` is about the ROCm SDK. The work it serves is wider than ROCm. The goal is to get local LLM inference running well on AMD RDNA hardware, and on some of that hardware ROCm is not the fastest or the most robust path.

llama.cpp has a second AMD backend: Vulkan through Mesa's RADV driver. It needs no ROCm at all, and its shaders are SPIR-V, compiled for whatever GPU the driver finds, so one image serves every RDNA generation.

Measured on a Strix Halo (gfx1151) laptop, llama.cpp b11515, Qwen3-4B Q4_K_M, `llama-bench` on both backends at the same commit:

| Measure | Vulkan (RADV) | ROCm (HIP) |
|---|---|---|
| Decode (tok/s) | 76 | 56 |
| Prefill at depth 0 (tok/s) | about 1700 | about 1700 |
| Prefill at 16k depth (tok/s) | 575 (ubatch 256) | 684 (ubatch 1024) |
| Best ubatch | 256 | 1024 |
| Correctness failures | none | |

Vulkan decodes about 35% faster on this APU, prefill is level at short context, and ROCm keeps an edge in prefill at long depth. Each backend has its own best micro-batch, so a fair comparison tunes each one separately.

In a separate setup, a Mesa and virglrenderer version mismatch made llama.cpp fall back to the CPU without an error. The Mesa version is therefore part of what a Vulkan image is, not an incidental package.

## Decision

1. **Scope.** The project is AMD GPU enablement: ROCm and Vulkan (Mesa RADV) build and serve images for RDNA. ROCm remains the lineage for every engine; Vulkan is added where an engine has a Vulkan backend, starting with llama.cpp.
2. **A separate Containerfile.** `Containerfile.llamacpp-vulkan` builds llama.cpp with `GGML_VULKAN=ON` on Fedora and ships it on `fedora-minimal`. It does not use the ROCm bases and contains no ROCm. `make llamacpp BACKEND=vulkan` selects it; `BACKEND=rocm` is the default and unchanged.
3. **Pinned bases and Mesa.** Both Fedora bases are pinned by digest in `versions.mk`. Mesa (`mesa-vulkan-drivers`, `mesa-filesystem`) is pinned to one signed Koji build (`MESA_VERSION`), checked against the Fedora key, asserted after install, and recorded in the image tag and label. A newer Mesa is a different `MESA_VERSION`, which builds a separately tagged image.
4. **Same source machinery.** The Vulkan build takes the same `REF` (branch, PR, tag or commit), `LLAMACPP_REPO` and `CACHEBUST` handling as the ROCm build, and the same serve and bench variants. It also labels the commit it built.
5. **Comparison is a first-class target.** `make bench/ab` runs `llama-bench` on both backends at the same `REF` against the same model and records the host conditions (GPU clock policy, IOMMU, TuneD profile) beside the results.

## What does not change

- The ROCm SDK lineage (`Containerfile.rocm-therock`, `rocm-build`, `rocm-runtime`) and its tags.
- The load-bearing build invariants 1 to 6 in `AGENTS.md`: comgr retention, no strip on ROCm libraries, no `GPU_TARGETS` `ENV` in a base, scoping before the shipped layer, `torch_shm_manager`, and reasserting de-vendored wheels. None of them is relaxed; they do not apply to the Vulkan image because it carries no ROCm.
- vLLM and Lucebox stay ROCm-only. `GPU_TARGETS` keeps its meaning for ROCm builds and is ignored by the Vulkan build.
- `versions.mk` stays the single source of pins; the new Containerfile carries no pin defaults.

## Alternatives considered

- **A separate repository for Vulkan images.** Rejected. The two backends are compared against each other constantly, at the same llama.cpp ref and with the same model, and the A/B target, recipe system, SBOM and CI live here. A second repository would duplicate that tooling and make the comparison a cross-repository chore.
- **No Vulkan.** Rejected on the measurements above: on gfx1151 Vulkan is the faster decoder and had no correctness failures, so leaving it out would leave the best-performing AMD path for that hardware unserved.
- **A `BACKEND` switch inside `Containerfile.llamacpp`.** Rejected. The two builds share no stage: different base images, toolchains, CMake flags and runtime packages. One file would need conditional logic in most `RUN`s, and a Containerfile has no clean way to branch on a build arg. Two files keep each one linear; the switch lives in the Makefile, where branching is natural.
- **Vulkan on top of `rocm-runtime`.** Rejected. It would ship about 1 GB of ROCm that the Vulkan backend never loads, and tie the Vulkan image to the ROCm version and `GPU_TARGETS`.
- **Mesa from the Fedora updates repository, unpinned.** Rejected. The updates repository keeps only the newest build, so the image would change under the same tag, and a driver regression or mismatch would be invisible.

## Status

Accepted.

## Consequences

### Positive

- One project builds and compares both AMD paths for llama.cpp, at the same ref, with the same tooling.
- The Vulkan image is small (Fedora-minimal plus Mesa) and serves every RDNA generation without per-arch builds.
- The Mesa version that produced a result is recorded in the image tag and label.

### Negative

- A second dependency stream to maintain: Fedora base digests and the Mesa pin, bumped by hand.
- A pinned Mesa build depends on the LLVM and SPIR-V libraries of its Fedora release; if Fedora rebases those, the old pin fails to install and must be bumped.
- The Vulkan image needs the host's render nodes and a working RADV (an AMD GPU on the amdgpu kernel driver).

## References

- [Backend Build Graph: ROCm, Vulkan and the NPU](../architecture/backends.md)
- [Shared ROCm SDK Base Lineage](../architecture/base-lineage.md)
- [Inference Runtimes Architecture & Trade-offs](../architecture/inference-runtimes.md)
