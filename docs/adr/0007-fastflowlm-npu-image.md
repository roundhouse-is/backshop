---
type: Decision
title: "ADR 0007: FastFlowLM Image for the XDNA2 NPU"
description: Add a FastFlowLM serve image for the AMD XDNA2 NPU beside the GPU backends, built from signature-checked, version-pinned Copr RPMs on the same pinned Fedora bases, with no driver in the image.
status: stable
tags: [adr, scope, npu, xdna2, fastflowlm, copr, amdxdna]
---

# ADR 0007: FastFlowLM Image for the XDNA2 NPU

## Context

[ADR 0006](0006-vulkan-backend-and-amd-enablement-scope.md) widened the project from ROCm to AMD enablement for RDNA GPUs. The same Ryzen AI parts that carry the RDNA3.5 iGPU also carry an XDNA2 NPU (`/dev/accel/accel0`, in-tree `amdxdna` driver), and FastFlowLM runs LLMs on it. An NPU decodes at low power and leaves the iGPU free, so a host can serve one model on each at once.

The user space is packaged outside this project: the Copr project `abn/amd-npu` builds the RPMs `fastflowlm`, `fastflowlm-hrx`, `hrx` and the XRT pieces. FastFlowLM ships two runtimes as alternatives behind `/usr/bin/flm`: `fastflowlm-xrt` (needs XRT) and `fastflowlm-hrx` (needs only `hrx`, which talks to the accel node directly). A throwaway image that let the package manager pick installed both and weighed 1.04 GB.

Measured on a Ryzen AI 9 HX 470 laptop (8-column NPU, firmware 1.1.2.64, `amdxdna` 0.10, kernel 7.2), image `flm` 1.0.7, `qwen3:0.6b` on the NPU and a 0.8B IQ4_XS GGUF in the Vulkan llama.cpp image on the iGPU, `make bench/npu WITH_VULKAN=1`:

| Measure | Alone | Together |
|---|---|---|
| NPU decode (tok/s) | 67.2 | 56.2 (-16%) |
| NPU time to first token (s) | 0.69 | 0.94 |
| iGPU decode (tok/s) | 91.3 | 70.1 (-23%) |

The two share the SoC's memory bandwidth, so running both costs each some speed. The figures vary with the models; they are an example, not a rating.

## Decision

1. **Scope.** The project covers the XDNA2 NPU for LLM serving with FastFlowLM, beside the GPU backends. It builds the image; the driver is the host's in-tree `amdxdna` and is not in the image.
2. **A separate Containerfile.** `Containerfile.flm` builds on the same digest-pinned `fedora` and `fedora-minimal` bases as the Vulkan image (`FLM_BUILD_BASE` and `FLM_RUNTIME_BASE` in `versions.mk` alias the Vulkan pins, so one digest bump moves both). `make flm` selects it; nothing else changes.
3. **Pinned, verified packages.** `fastflowlm`, `fastflowlm-hrx` (one build, `FLM_VERSION`) and `hrx` (`HRX_VERSION`) are downloaded from the Copr repository at those exact builds. The Copr project key is fetched, its fingerprint compared with `COPR_KEY_FPR` in `versions.mk`, and only then used; each RPM must carry a valid signature by that key (the signature level is forced, as rpm 6 checks digests only by default). A key that does not match the pin fails the build. The installed packages' signature key and versions are asserted again in the shipped stage and recorded in labels.
4. **Mutually exclusive `hrx` and `xrt` variants.** `FLM_RUNTIME` (`hrx` default, or `xrt` via `FLM_RUNTIME=xrt` or `make flm/xrt`) selects between two targets backed by a shared `copr-key` stage in `engines/flm/Containerfile.npu`:
   - `serve` (`hrx`, default, 241 MB): installs `fastflowlm`, `fastflowlm-hrx`, `hrx` with zero XRT, asserts `/usr/bin/flm` resolves to `flm-hrx`, and tags `<IMAGE_REGISTRY>/flm:<FLM_VERSION>-hrx<HRX_VERSION>`.
   - `serve-xrt` (`xrt`, 482 MB): installs `fastflowlm`, `fastflowlm-xrt`, `xrt-base`, `xrt-npu`, and `xrt-plugin-amdxdna` at pinned `FLM_VERSION` and `XRT_VERSION`, registers `/opt/xilinx/xrt/lib64/` via `ldconfig`, verifies no missing shared libraries across `/usr/bin/flm-xrt` and `/usr/lib64/flm/xrt/*.so`, forbids `fastflowlm-hrx` and `hrx`, and tags `<IMAGE_REGISTRY>/flm:<FLM_VERSION>-xrt<XRT_VERSION>`.
5. **Run contract.** The container needs `/dev/accel/accel0` and an unlimited memlock limit (`--ulimit memlock=-1:-1`); `flm` fails under a low limit, and `flm validate` reports it. `make run BACKEND=npu` and `make bench/npu` run `flm validate` before serving and fail fast if the stack is not ready. Models are mounted read-only at `/flm/models/<dir>`; the image sets `FLM_MODEL_PATH=/flm` and `FLM_DISABLE_UPDATE_CHECK=1` and its entrypoint is `/usr/bin/flm`. It runs as root in the container like the other images; under rootless podman that is the host user.
6. **The split.** Copr builds the packages, this project builds the images from them, and a consumer pins an image by digest. This project does not package FastFlowLM and does not select models.
7. **CI builds, never runs.** The workflow builds the `flm` engine; no NPU exists in CI, so nothing is run there.
8. **Out of scope.** Media engines (whisper, Kokoro, sd.cpp) are not built here; they live in a separate engines project built on these base images.

## What does not change

- The ROCm lineage, the Vulkan image and every load-bearing invariant in `AGENTS.md`. None applies to this image, which has no ROCm and no GPU code.
- `versions.mk` stays the single source of pins; `Containerfile.flm` carries no pin defaults.

## Alternatives considered

- **Keep the image in the consumer's repository.** Rejected. It is an AMD enablement image with the same pin-and-verify needs as the Mesa one, and the digest-pinned bases, SBOM and CI live here.
- **Install through the Copr plugin with `dnf copr enable`.** Rejected. It trusts whatever key the API returns at build time; the pinned fingerprint is the check.
- **Install `fastflowlm-xrt` as well, or only.** Rejected. It adds XRT and its plugin (about 180 MB installed) for a runtime the hrx path does not need.
- **Build FastFlowLM from source here.** Rejected. The Copr project already packages it; building it here would fork the packaging.
- **Mount the models into the image.** Rejected. Models are large and user-specific; they stay on the host, read-only.

## Status

Accepted.

## Consequences

### Positive

- One signed, pinned image of the NPU user space that a consumer can pin by digest.
- A wrong or rotated key, a missing build or a wrong Fedora release fails the build with the reason.
- The driver stays the host's, so a kernel update needs no image rebuild.

### Negative

- A new dependency stream: the Copr builds (and the Copr project's retention of old builds) and the key, bumped by hand.
- The NPU is x86_64 only and has no CI test; a real check needs an NPU host.
- The image digest is local until pushed; a registry digest exists only after the consumer's push.

## References

- [FastFlowLM on the XDNA2 NPU](../guides/fastflowlm-npu.md)
- [Backend Build Graph: ROCm, Vulkan and the NPU](../architecture/backends.md)
- [ADR 0006: Vulkan Backend and AMD Enablement Scope](0006-vulkan-backend-and-amd-enablement-scope.md)
