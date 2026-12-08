---
okf_version: "0.2"
---

# backshop Knowledge Base

Committed documentation bundle for backshop: inference engine images built by engine, with AMD first class through ROCm and Vulkan (Mesa RADV) for RDNA (RDNA3, RDNA3.5, and RDNA4) and the XDNA2 NPU. It provides lightweight, de-vendored, layer-cached OCI container images for compiling and serving inference runtimes, and adds a vendor only once an image is tested on its hardware.

## Navigation

- [Overview](overview.md)
- [Knowledge Base Log](log.md)

### Architecture
- [Shared ROCm SDK Base Lineage](architecture/base-lineage.md)
- [Inference Runtimes Architecture & Trade-offs](architecture/inference-runtimes.md)
- [Backend Build Graph: ROCm, Vulkan and the NPU](architecture/backends.md)

### Architecture Decision Records (ADRs)
- [ADR 0001: Retention of rocm-comgr on RDNA4 (gfx1201)](adr/0001-comgr-retention-gfx1201.md)
- [ADR 0002: Scope rocBLAS Kernels Before the Shipped Layer](adr/0002-single-layer-rocblas-prune.md)
- [ADR 0003: Absolute Prohibition of Stripping ROCm Shared Libraries](adr/0003-forbid-elf-stripping-64k-pages.md)
- [ADR 0004: De-vendored vLLM and PyTorch Lineage](adr/0004-vllm-devendor-pipeline.md)
- [ADR 0005: From-Source Lucebox Build for RDNA4 (gfx1201)](adr/0005-lucebox-from-source-patches.md)
- [ADR 0006: Vulkan Backend and AMD Enablement Scope](adr/0006-vulkan-backend-and-amd-enablement-scope.md)
- [ADR 0007: FastFlowLM Image for the XDNA2 NPU](adr/0007-fastflowlm-npu-image.md)
- [ADR 0008: backshop, a Vendor-Neutral Build of Engine Images](adr/0008-backshop-layout-by-engine.md)

### Operator Guides
- [Runtime Performance Tuning Guide](guides/runtime-tuning.md)
- [Backend A/B Benchmarking](guides/backend-ab-benchmark.md)
- [FastFlowLM on the XDNA2 NPU](guides/fastflowlm-npu.md)
- [Container Footprint & Layer Pruning Guide](guides/footprint-pruning.md)
- [Standalone Portable Bundle Extraction](guides/portable-tarballs.md)
- [Community Forks & Specialized Engines Guide](guides/community-forks-and-engines.md)
- [Engine Recipe Specification & System](guides/recipe-specification.md)
- [Consuming backshop Images and Extending the Build](guides/consuming-backshop.md)
- [Website](guides/website.md)

### Reference & Specifications
- [Version Matrix & Container Tag Specification](reference/matrix-and-tags.md)
- [Runtime & Build Environment Variables Inventory](reference/environment-variables.md)
- [AMD Hardware Support & Architecture Matrix](reference/hardware-support.md)
