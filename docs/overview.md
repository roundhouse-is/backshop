---
type: Reference
title: Overview
description: Overview of the backshop knowledge base (inference engine images, AMD first class with ROCm and Vulkan for RDNA), its scope, and documentation structure.
status: stable
tags: [overview, documentation, rocm, vulkan, containers]
---

# Overview

This documentation bundle provides the technical specifications, architectural decisions, footprint audits, and operator guides for backshop, which builds one image per inference engine on the bases and pin files beside it.

## Scope

The project is backshop: inference engine images for the hardware each engine runs on. AMD is first class today: ROCm and Vulkan (Mesa RADV) build and serve images for RDNA (RDNA3, RDNA3.5 and RDNA4), and FastFlowLM serves on the XDNA2 NPU. The layout decision is [ADR 0008](adr/0008-backshop-layout-by-engine.md).

- **ROCm** is the lineage for `llamacpp`, `sdcpp`, `audiocpp`, `vllm`, and `lucebox`, as well as the de-vendored PyTorch base image (`pytorch`, built via `make pytorch` or `WITH_VLLM=0`): images compile on `rocm-build` and ship on `rocm-runtime`, and every ROCm invariant (comgr retention, no strip on ROCm libraries, no `GPU_TARGETS` `ENV` in a base, scoping before the shipped layer) holds as before.
- **Vulkan** covers engines with a Vulkan backend (`llamacpp`, `sdcpp`, `audiocpp`, and `loom`). Those images run on Mesa's RADV driver, carry no ROCm, and pin the Mesa build they ship.
- **HRX Loom** (`engines/loom/`) ships the SHA256-pinned `hrx-loom` wheel on digest-pinned Fedora bases for both AMD GPUs (`BACKEND=rocm`, using bundled `libamdf` directly over `/dev/kfd` and `/dev/dri` with no ROCm SDK) and Vulkan 1.3 (`BACKEND=vulkan`, Koji-pinned Mesa RADV), with a minimal native `serve` image and an optional `import` variant carrying Python and `loom-fetch`.
- **Infinity** (`engines/infinity/`) layers the SHA256-pinned `infinity_emb` embedding server, with a patch for CLIP-style custom models, on the torch-only `pytorch` image, so it inherits the ROCm lineage without adding ROCm libraries.
- **Diffusers** (`engines/diffusers/`) layers `rh-diffusers-serve` and the SHA256-pinned `diffusers` wheel on the torch-only `pytorch` image (`serve` for image/audio), with a layered `video` target (`-video` tag) adding H.264 MP4 codecs (`imageio-ffmpeg`, PyAV) and video pipeline helpers.
- **vLLM-Omni** (`engines/vllm-omni/`) layers the SHA256-pinned `vllm-omni` wheel on the ROCm `vllm` image with AITER disabled (`VLLM_ROCM_USE_AITER=0`) and the nondeterministic MIOpen implicit-GEMM conv solver disabled for RDNA targets.
- **NPU** covers the XDNA2 NPU in Ryzen AI parts through FastFlowLM (`FLM_RUNTIME=hrx` by default, or `FLM_RUNTIME=xrt` / `make flm/xrt` for the full XRT stack). The image holds only the user space (the driver is the host's in-tree `amdxdna`), takes its RPMs from a Copr project at pinned, signature-checked builds, and needs `/dev/accel/accel0` and an unlimited memlock limit. Remaining media engines (whisper, Kokoro) are out of scope: a separate engines project builds them on these base images. (`stable-diffusion.cpp` was later added in `engines/sdcpp/` for ROCm and Vulkan image generation and editing, and `audio.cpp` in `engines/audiocpp/` for ROCm and Vulkan audio inference.)

The reasons, the measurements behind them, and what stays unchanged are in [ADR 0006](adr/0006-vulkan-backend-and-amd-enablement-scope.md); the NPU image is in [ADR 0007](adr/0007-fastflowlm-npu-image.md).

## Bundle Structure

### Architecture & Decisions
- [Shared ROCm SDK Base Lineage](architecture/base-lineage.md): Multi-stage build graph, relocatable TheRock SDK tree, compiler toolchain isolation, and layer caching.
- [Inference Runtimes Architecture & Trade-offs](architecture/inference-runtimes.md): Architectural comparison of llama.cpp, vLLM, and lucebox.
- [Backend Build Graph: ROCm, Vulkan and the NPU](architecture/backends.md): How the ROCm and Vulkan (Mesa RADV) llama.cpp images and the FastFlowLM NPU image are built, pinned, tagged and labelled.
- [Architecture Decision Records (ADRs)](adr/index.md): Records 0001 through 0008 documenting load-bearing build invariants (comgr, rocBLAS kernel scoping before the shipped layer, strip prohibition, vLLM de-vendor pipeline, lucebox from-source patches), the Vulkan backend and AMD enablement scope, the FastFlowLM NPU image, and the vendor-neutral layout by engine.

### Operator Guides
- [Runtime Performance Tuning Guide](guides/runtime-tuning.md): Operator knobs, APU vs discrete profiles, HIPGraphs, FP8 KV cache, SDMA configuration, and the Vulkan backend (ubatch, ggml-vulkan and RADV knobs).
- [Backend A/B Benchmarking](guides/backend-ab-benchmark.md): `make bench/ab`, the host conditions to record first (GPU clocks, IOMMU, TuneD), and reading the ROCm against Vulkan result.
- [FastFlowLM on the XDNA2 NPU](guides/fastflowlm-npu.md): the NPU image, the host requirements (amdxdna, firmware, memlock), the tag-addressed model directory, `make run BACKEND=npu`, `make bench/npu`, and who builds what.
- [Container Footprint & Layer Pruning Guide](guides/footprint-pruning.md): Layer budget, transitive dependency purge, and the 16.3 GB to 7.48 GB vLLM reduction audit.
- [Standalone Portable Bundle Extraction](guides/portable-tarballs.md): Extraction recipe, RUNPATH patching, closure verification, and bare-metal runtime execution.
- [Community Forks & Specialized Engines Guide](guides/community-forks-and-engines.md): Building llama.cpp and vLLM forks, the Strix Halo MMQ patch analysis, and halogen-server deployment.
- [Engine Recipe Specification & System](guides/recipe-specification.md): Declarative `recipes/*.mk` format and the `make recipe/<name>` workflow.
- [Consuming backshop Images and Extending the Build](guides/consuming-backshop.md): Building `FROM` an engine image or a base, pinning by digest, building without make, and adding an engine, a vendor or a fork.
- [Website](guides/website.md): The landing page and themed docs in `site/`, `make site`, the Cloudflare deploy settings, and the steps open before launch.

### Reference & Specifications
- [Version Matrix & Container Tag Specification](reference/matrix-and-tags.md): Tag syntax, `versions/` pins and line selection, SDK family derivation, and CI workflows.
- [Runtime & Build Environment Variables Inventory](reference/environment-variables.md): Complete dictionary of build ARGs and runtime ENVs.
- [AMD Hardware Support & Architecture Matrix](reference/hardware-support.md): Microarchitectural analysis and target specifications for RDNA3, RDNA3.5, RDNA4, and CDNA.

## Core Invariants

1. **Docs Move with Code**: Any structural or functional change to containers, build arguments, or environment variables is reflected in this documentation bundle simultaneously.
2. **Empirically Verified**: Performance figures and memory footprints are backed by hardware-verified runs on target AMD silicon, with the backend and driver versions they were measured on.
3. **Public-Ready**: Documentation is free of local home paths, host-specific secrets, and internal progress tracking.
