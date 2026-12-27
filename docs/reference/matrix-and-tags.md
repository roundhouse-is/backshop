---
type: Reference
title: Version Matrix & Container Tag Specification
description: Specification of container image tag syntax, release lines, versions/ configuration (vendor-neutral and AMD pins), SDK family derivation, and CI/CD workflows.
status: stable
tags: [reference, matrix, tags, versioning, release, rocm, vulkan, mesa]
---

# Version Matrix & Container Tag Specification

This reference specification documents the version matrix, container tagging syntax, release lines, and build derivation of the project.

---

## 1. Container Image Tag Syntax

ROCm image tags encode the ROCm SDK version, the GPU target set, and the engine reference or capability variant. `<arch>` is `GPU_TARGETS` with `;` replaced by `-` (`ARCH_TAG`). Vulkan llama.cpp tags encode the Mesa build instead of a ROCm version and target set, because their SPIR-V shaders run on any Vulkan GPU.

### Tag Grammar

```text
localhost/llamacpp:rocm<ver>-<arch>[-<fork-owner>-<fork-repo>]-<ref>[-bench|-video]
localhost/llamacpp:vulkan-mesa<mesa-ver>[-<fork-owner>-<fork-repo>]-<ref>[-bench|-video]
localhost/sdcpp:rocm<ver>-<arch>[-<fork-owner>-<fork-repo>]-<ref>
localhost/sdcpp:vulkan-mesa<mesa-ver>[-<fork-owner>-<fork-repo>]-<ref>
localhost/audiocpp:rocm<ver>-<arch>[-<fork-owner>-<fork-repo>]-<ref>
localhost/audiocpp:vulkan-mesa<mesa-ver>[-<fork-owner>-<fork-repo>]-<ref>
localhost/vllm:rocm<ver>-<arch>[-<fork-owner>-<fork-repo>][-<ref>|-vllm0.26][-video]
localhost/vllm-omni:<vllm-omni-ver>-rocm<ver>-<arch>
localhost/pytorch:rocm<ver>-<arch>
localhost/infinity:<infinity-ver>-rocm<ver>-<arch>
localhost/diffusers:<diffusers-ver>-rocm<ver>-<arch>[-video]
localhost/flm:<flm-ver>-hrx<hrx-ver>
localhost/flm:<flm-ver>-xrt<xrt-ver>
localhost/loom:rocm-<loom-ver>[-import]
localhost/loom:vulkan-mesa<mesa-ver>-<loom-ver>[-import]
localhost/lucebox:[<fork-owner>-<fork-repo>-]<ref>-<lucebox-arch>[-bsa]
localhost/rocm-runtime:<ver>-<arch>
localhost/rocm-build:<ver>-<arch>
```

`localhost` is the default registry; `IMAGE_REGISTRY=<registry>` prefixes every name below without changing any tag. Base images are tagged by ROCm version and target set, so builds for different target sets do not overwrite each other. `/` in a ref or fork path becomes `-` in the tag. The fork segment is omitted for the upstream repositories (`ggml-org/llama.cpp`, `vllm-project/vllm`, `Luce-Org/lucebox`).

GitHub Release tags follow, with the ROCm segment present when a ROCm engine was built, the Mesa segment when `llamacpp-vulkan` was, and the FastFlowLM segments when `flm` or `flm-xrt` was:

```text
<engines>-<ref>[-rocm<ver>-<arch>][-mesa<mesa-ver>][-flm<flm-ver>[-hrx<hrx-ver>][-xrt<xrt-ver>]]
```

### Component Definitions

| Field | Description | Examples |
|---|---|---|
| `<ver>` | AMD ROCm SDK release (`ROCM_VERSION`), a release or dated nightly string | `10.2.0`, `7.13.0a20260515` |
| `<arch>` | `GPU_TARGETS` joined with `-` | `gfx1201`, `gfx1100-gfx1150-gfx1151-gfx1201` |
| `<mesa-ver>` | Fedora version-release of the pinned Mesa build (`MESA_VERSION`), Vulkan images only | `26.3.3-1.fc45`, `26.2.8-1.fc45` |
| `<flm-ver>`, `<hrx-ver>`, `<xrt-ver>` | Fedora version-release of pinned `fastflowlm` / `fastflowlm-hrx` / `fastflowlm-xrt` (`FLM_VERSION`), `hrx` (`HRX_VERSION`), and XRT packages (`XRT_VERSION`), FastFlowLM images only | `1.0.17-1.fc45`, `0.3.0-8.fc45`, `2.28.58-1.fc45` |
| `<loom-ver>` | Pinned `hrx-loom` PyPI release (`LOOM_VERSION`), HRX Loom images only | `0.3.0` |
| `<infinity-ver>` | Pinned `infinity_emb` PyPI release (`INFINITY_VERSION`), Infinity images only | `0.0.80` |
| `<diffusers-ver>` | Pinned `diffusers` PyPI release (`DIFFUSERS_VERSION`), Diffusers images only | `0.43.0` |
| `<vllm-omni-ver>` | Pinned `vllm-omni` PyPI release (`VLLM_OMNI_VERSION`), vLLM-Omni images only | `0.36.0rc1` |
| `-video` | `VARIANT=video` (`make llamacpp/video`, `make vllm/video`, `make diffusers/video`): layers `ffmpeg-free` onto `llamacpp` (ROCm and Vulkan), `ffmpeg-free` plus Python video decoders (`av`, `opencv-python-headless`) onto `vllm`, or H.264 codecs and video pipeline helpers onto the Diffusers `serve` image | `-video` |
| `-import` | `VARIANT=import` (`make loom/import`): adds Python and `hrx-loom[hf]` (`loom-fetch`) to the minimal native Loom `serve` image | `-import` |
| `<fork-owner>-<fork-repo>` | `owner/repo` path of a non-default fork repository (shorthand or any git URL), for llama.cpp, vLLM and lucebox | `charlie12345-ROCmFPX`, `me-lucebox` |
| `<ref>` | Branch, tag, PR ref or commit SHA | `master`, `b4821`, `4c91581ed3935a4f74262c09a98bcc319044e7a9` |
| `-bench` | `VARIANT=bench`: serve binaries plus `llama-bench` and `llama-batched-bench` | `-bench` |
| `-vllm0.26` | `VLLM_VERSION=0.26` source build of `v0.26.0` | `-vllm0.26` |
| `-bsa` | `LUCEBOX_ENABLE_BSA=ON` | `-bsa` |

### Standard Tag Examples

- **`llama.cpp` server, default targets:**
  `localhost/llamacpp:rocm10.2.0-gfx1100-gfx1150-gfx1151-gfx1201-master`
- **`llama.cpp` bench, single target:**
  `localhost/llamacpp:rocm10.2.0-gfx1201-b4821-bench`
- **`llama.cpp` fork:**
  `localhost/llamacpp:rocm10.2.0-gfx1151-halo-box-strix-llama.cpp-master`
- **`llama.cpp` on Vulkan, serve and bench:**
  `localhost/llamacpp:vulkan-mesa26.3.3-1.fc45-b11515`
  `localhost/llamacpp:vulkan-mesa26.3.3-1.fc45-b11515-bench`
- **`llama.cpp` on Vulkan, newer Mesa (`MESA_VERSION=26.3.3-1.fc45`):**
  `localhost/llamacpp:vulkan-mesa26.3.3-1.fc45-b11515`
- **FastFlowLM on the XDNA2 NPU (`hrx` default and `xrt`):**
  `localhost/flm:1.0.17-1.fc45-hrx0.3.0-8.fc45`
  `localhost/flm:1.0.17-1.fc45-xrt2.28.58-1.fc45`
- **HRX Loom (AMD GPU via `libamdf`, serve and import):**
  `localhost/loom:rocm-0.3.0`
  `localhost/loom:rocm-0.3.0-import`
- **HRX Loom on Vulkan (Mesa RADV, serve and import):**
  `localhost/loom:vulkan-mesa26.3.3-1.fc45-0.3.0`
  `localhost/loom:vulkan-mesa26.3.3-1.fc45-0.3.0-import`
- **`vLLM` default (prebuilt wheel, or the compiled fallback; same tag):**
  `localhost/vllm:rocm10.2.0-gfx1201`
- **`vLLM` source build (0.26):**
  `localhost/vllm:rocm10.2.0-gfx1201-vllm0.26`
- **`pytorch` (`WITH_VLLM=0`, de-vendored torch stack without vLLM):**
  `localhost/pytorch:rocm10.2.0-gfx1201`
- **`lucebox`:**
  `localhost/lucebox:4c91581ed3935a4f74262c09a98bcc319044e7a9-gfx1100-gfx1151-gfx1201`
  `localhost/lucebox:4c91581ed3935a4f74262c09a98bcc319044e7a9-gfx1201-bsa`
- **`lucebox` fork (`LUCEBOX_REPO=me/lucebox LUCEBOX_REF=main`) and its BSA lane:**
  `localhost/lucebox:me-lucebox-main-gfx1100-gfx1151-gfx1201`
  `localhost/lucebox:me-lucebox-main-gfx1201-bsa`
- **Bases:**
  `localhost/rocm-runtime:10.2.0-gfx1100-gfx1150-gfx1151-gfx1201`

---

## 2. Release Lines: Go-Forward vs. Stable

The build matrix has two torch lines because the PyTorch ROCm wheel ABI crossed CPython minor versions. The line is selected from the series (first two components) of `ROCM_VERSION`.

```mermaid
flowchart TD
    A[Requested ROCM_VERSION] --> B{Series 7.15 or 10.x?}
    B -->|Yes| C[Go-Forward Line]
    B -->|No| D[Stable Line]

    subgraph Go-Forward Line
        C --> C1[Python 3.14 cp314]
        C --> C2[PyTorch 2.14.0]
        C --> C3[whl-next index]
        C --> C4[One device wheel per GPU target]
    end

    subgraph Stable Line
        D --> D1[Python 3.13 cp313]
        D --> D2[PyTorch 2.11.0+rocm7.13.0]
        D --> D3[Per-family legacy index]
        D --> D4[One GPU family per image]
    end
```

### Line Comparison Matrix

| Property | Go-Forward Line | Stable Line |
|---|---|---|
| **ROCm SDK Version** | `10.2.0` (default; series `10.x` or `7.15`) | `7.13.0a20260515` (`STABLE_VER`; any other series) |
| **Python ABI (`PYVER`)** | `3.14` (`cp314`) | `3.13` (`cp313`) |
| **PyTorch Pin** | `2.14.0+rocm10.2.0` | `2.11.0+rocm7.13.0` |
| **Torchvision Pin** | `0.29.0+rocm10.2.0` | `0.26.0+rocm7.13.0` |
| **Torchaudio Pin** | `2.11.0.3+rocm10.2.0` | `2.11.0+rocm7.13.0` |
| **Triton** | `3.9.0+git0a6e13e6.rocm10.2.0` (resolved from torch's metadata) | `3.6.0+rocm7.13.0` (resolved from torch's metadata) |
| **flash-attn** | `FLASH_ATTN_WHL`: `flash_attn-2.8.3-py3-none-any.whl`, AMD's Triton AMD build (pure Python, no torch ABI) | same wheel |
| **Wheel Index** | `https://stable.repo.amd.com/rocm/whl-next/` | `https://repo.amd.com/rocm/whl/<FAMILY>/` |
| **Device Kernels** | `amd_torch_device_<arch>` wheels per GPU target plus their family wheels, resolved through `TORCH_DEVICE_EXTRAS`, dropping `.kpack` files | Embedded in the torch wheel |
| **GPU target sets** | Any mix of families | One family per image; a multi-family set fails fast |
| **vLLM** | A wheel built from `GO_FORWARD_VLLM_REF` (`v0.36.0`, plus any optional `GO_FORWARD_VLLM_PATCH`) when `VLLM_WHL` or `GO_FORWARD_VLLM_WHL` names one and `engines/vllm/vllm-check.py` accepts it, else the same release compiled (`VLLM_SOURCE=auto`); AMD publishes no 0.36 wheel | No wheel supply path: `make vllm` compiles `STABLE_VLLM_REF` (`v0.28.0`, the newest upstream release pinning torch 2.11) |

### Pin Notes

- **Stable line:** The stable pins are a matched set from the legacy per-family index: torch 2.11.0, torchvision 0.26.0, torchaudio 2.11.0, all `+rocm7.13.0`; triton 3.6.0+rocm7.13.0 is resolved from torch's metadata. The vLLM runtime stage runs `import torch, torchvision, torchaudio; torch.ops.torchvision.nms`, so a mismatched set fails the build.
- **Go-forward device wheels:** The `torch 2.14` multi-arch wheel contains no GPU kernels in `libtorch_hip.so`. GPU kernels reside in per-architecture wheels (`amd_torch_device_gfx1201`, `amd_torch_device_gfx1150`, and so on, published for `gfx1100`, `gfx1101`, `gfx1150`, `gfx1151`, `gfx1200`, `gfx1201`, `gfx908`, `gfx90a`, `gfx942`) that place `.kpack` files on disk. The Makefile passes `TORCH_DEVICE_EXTRAS=device-<arch>,...` for every `GPU_TARGETS` entry; each extra pulls the per-arch wheel and its family wheel (`amd-torch-device-gfx110x`, `gfx115x`, `gfx12-0`).
- **vLLM and torch are paired:** A vLLM wheel's native extensions load against exactly one torch series (measured: vllm 0.27.1.dev5 loads only against torch 2.12.0, vllm 0.29.1.dev0 only against torch 2.13.0, vllm 0.34.0/0.35.0 against torch 2.14.0; v0.36.0 pins `torch == 2.14.0` in `pyproject.toml`). The go-forward torch is the series the wheel is compiled against, which is why vLLM 0.34.0 moved the pin to 2.14.0. `engines/vllm/vllm-check.py` verifies the pairing and the GPU-target coverage in the `closure` stage; `make vllm-candidates` finds the next passing pair from AMD's index.
- **CDNA:** a wheel built here covers exactly the `GPU_TARGETS` it was built for, so `ENABLE_CDNA=1` needs a wheel built with those targets (`make vllm-wheel ENABLE_CDNA=1`) or the compile path. AMD's `0.32.1.dev0` candidate carries gfx90a, gfx942, gfx950, gfx1100-1103, gfx1150-1153 and gfx1200/1201 but not gfx908, so a gfx908 target would compile.
- **SDK/torch mismatch:** The torch wheels are built against `GO_FORWARD_TORCH_ROCM`. When `ROCM_VERSION` differs from it, `make vllm` prints a warning and still build.

---

## 3. Configuration Architecture: `versions/`

`versions/common.mk` owns the vendor-neutral pins (the Fedora release, the digest-pinned Fedora bases, Mesa) and `versions/amd.mk` owns the AMD pins (the ROCm SDK, GPU targets, both torch lines, XDNA). The Makefile includes both and passes the values to the Containerfiles as build args; the Containerfiles carry no pin defaults, so images are built through `make`.

### What It Defines

- `FEDORA_VERSION` (default `45`) in `versions/common.mk`, used by `scripts/portable-tarball.sh`. Base, Vulkan, NPU, Loom, and `vllm` builds use the digest-pinned `FEDORA_BUILD_BASE` and `FEDORA_RUNTIME_BASE`.
- Go-forward pins in `versions/amd.mk`: `GO_FORWARD_VER`, `GO_FORWARD_PY`, `GO_FORWARD_TORCH_ROCM`, the torch/torchvision/torchaudio versions (`GO_FORWARD_TORCH*`), `GO_FORWARD_INDEX`, `GO_FORWARD_FRAMEWORKS`, and the vLLM source and wheel pins (`GO_FORWARD_VLLM_REF`, `GO_FORWARD_VLLM_PATCH`, `GO_FORWARD_VLLM_WHL`, which is empty unless a built wheel is pinned, and `GO_FORWARD_AITER_WHL`).
- `FLASH_ATTN_WHL`, the single flash-attn pin for both lines.
- Stable pins: `STABLE_VER`, `STABLE_PY`, the torch/torchvision/torchaudio versions (`STABLE_TORCH*`), and the per-family index base (`STABLE_INDEX_BASE`).
- `GO_FORWARD_SERIES := 7.15 10.%`, the ROCm series that use the go-forward line.
- `ROCM_VERSION ?= $(GO_FORWARD_VER)`, `GPU_TARGETS`, `CDNA_TARGETS`, `ENABLE_CDNA`, and the derived `FAMILY`.
- Fedora bases for the non-ROCm engines in `versions/common.mk`: `FEDORA_BUILD_BASE` (`fedora:45`) and `FEDORA_RUNTIME_BASE` (`fedora-minimal:45`), each pinned by its multi-arch index digest; `MESA_VERSION` (default `26.3.3-1.fc45`, overridable); `MESA_KOJI`, the Koji package root; and `MESA_SIGNING_KEY` (`f577861e`), the Fedora 45 key whose signed copies the build downloads. See [Backend Build Graph: ROCm, Vulkan and the NPU](../architecture/backends.md).
- NPU pins (`make flm`, `make flm/xrt`): the same `FEDORA_*` bases, `FLM_VERSION` (default `1.0.17-1.fc45`), `HRX_VERSION` (default `0.3.0-8.fc45`, used when `FLM_RUNTIME=hrx`), `XRT_VERSION` (default `2.28.58-1.fc45`, used when `FLM_RUNTIME=xrt`), exact builds from the Copr project, `COPR_URL`, `COPR_KEY_URL`, and `COPR_KEY_FPR`, the full fingerprint of the Copr project key.
- HRX Loom pins (`make loom`): the same `FEDORA_*` bases (and `MESA_*` pins for `BACKEND=vulkan`), plus `LOOM_VERSION` (default `0.3.0`), `LOOM_WHL_URL`, and `LOOM_WHL_SHA256` in `versions/amd.mk`.

### Vulkan Pins

| Pin | Value | Why |
|---|---|---|
| `FEDORA_BUILD_BASE` | `registry.fedoraproject.org/fedora:45@sha256:e8f557c5...` | Build toolchain (gcc, glslc, Vulkan headers) fixed by digest |
| `FEDORA_RUNTIME_BASE` | `registry.fedoraproject.org/fedora-minimal:45@sha256:6f750689...` | Runtime base fixed by digest |
| `MESA_VERSION` | `26.3.3-1.fc45` (the newest signed Fedora 45 Mesa on Koji when pinned) | The RADV driver is part of the result; a Mesa mismatch has caused silent CPU fallback |
| `MESA_KOJI`, `MESA_SIGNING_KEY` | `https://kojipkgs.fedoraproject.org/packages/mesa`, `f577861e` | Koji keeps every build; the updates repository keeps only the newest |

To bump Mesa, pick a build from Fedora's update system for the same release, set `MESA_VERSION`, and rebuild. A build that is not signed yet, or not for the base's Fedora release, fails the `mesa` stage. Bump the base digests with `skopeo inspect --raw docker://<image>:45 | sha256sum`.

### NPU Pins

| Pin | Value | Why |
|---|---|---|
| `FLM_VERSION` | `1.0.17-1.fc45` | One build for `fastflowlm`, `fastflowlm-hrx` (`FLM_RUNTIME=hrx`), and `fastflowlm-xrt` (`FLM_RUNTIME=xrt`) (one source package) |
| `HRX_VERSION` | `0.3.0-8.fc45` | The `hrx` runtime library `fastflowlm-hrx` links against (`FLM_RUNTIME=hrx`, default, `241 MB`) |
| `XRT_VERSION` | `2.28.58-1.fc45` | Pinned `xrt-base`, `xrt-npu`, and `xrt-plugin-amdxdna` packages that `fastflowlm-xrt` links against (`FLM_RUNTIME=xrt` / `make flm/xrt`, `482 MB`) |
| `COPR_KEY_FPR` | `A06C4166E5F141EECF36F24C670C2EE221DB8200` | A key fetched from `COPR_KEY_URL` that does not match fails the build |

To bump FastFlowLM, list the project's builds (`coprctl` or the Copr web page), set `FLM_VERSION` and `HRX_VERSION` (and `XRT_VERSION` for XRT builds) to builds for the same Fedora release, and rebuild. The default `hrx` variant carries no XRT (`241 MB`); `FLM_RUNTIME=xrt` adds the pinned XRT packages (`482 MB`) when downstream engines or kernels require full XRT APIs such as `xrt::kernel` / `d3:lite`. If the Copr project rotates its key, verify the new fingerprint independently before changing `COPR_KEY_FPR`.

### HRX Loom Pins

| Pin | Value | Why |
|---|---|---|
| `LOOM_VERSION` | `0.3.0` | Pinned `hrx-loom` PyPI release; asserted against the wheel's `METADATA` version and carried in the image tag and labels |
| `LOOM_WHL_URL` | PyPI `manylinux_2_39_x86_64` wheel URL | Exact wheel downloaded in the `wheel` stage |
| `LOOM_WHL_SHA256` | `6252bb0df2623511...` | Verified with `sha256sum -c` before unpacking or installing |

To bump HRX Loom, query PyPI for the new `manylinux_2_39_x86_64` wheel URL and SHA256, update `LOOM_VERSION`, `LOOM_WHL_URL`, and `LOOM_WHL_SHA256` in `versions/amd.mk`, and rebuild.

### Infinity Pins

| Pin | Value | Why |
|---|---|---|
| `INFINITY_VERSION` | `0.0.80` | Pinned `infinity_emb` PyPI release, carried in the image tag and labels |
| `INFINITY_WHL_URL` | PyPI `py3-none-any` wheel URL | Exact wheel installed `--no-deps` |
| `INFINITY_WHL_SHA256` | `da974c66d9723f72...` | Verified with `sha256sum -c` before installing |
| `INFINITY_TRANSFORMERS` | `4.57.6` | transformers line the patched vision path is tested on |

To bump Infinity, update the three wheel pins in `versions/amd.mk`, check that every patch in `engines/infinity/patches/` still applies (the build fails if one does not), and re-run the reference comparison in `engines/infinity/README.md`.

### Diffusers Pins

| Pin | Value | Why |
|---|---|---|
| `DIFFUSERS_VERSION` | `0.43.0` | Pinned `diffusers` PyPI release, carried in image tag and labels |
| `DIFFUSERS_WHL_URL` | PyPI `py3-none-any` wheel URL | Exact wheel installed `--no-deps` onto `pytorch` |
| `DIFFUSERS_WHL_SHA256` | `8afb8ff1b09d6938...` | Verified with `sha256sum -c` before installing |

### vLLM-Omni Pins

| Pin | Value | Why |
|---|---|---|
| `VLLM_OMNI_VERSION` | `0.36.0rc1` | Pinned `vllm-omni` PyPI release matching `GO_FORWARD_VLLM_REF` (`v0.36.0`) |
| `VLLM_OMNI_WHL_URL` | PyPI `py3-none-any` wheel URL | Exact wheel installed `--no-deps` onto `vllm` |
| `VLLM_OMNI_WHL_SHA256` | `b0396a70c30e0176...` | Verified with `sha256sum -c` before installing |

### Include-Order Contract

The `Makefile` includes `versions/common.mk` and then `versions/amd.mk`, before `mk/` and therefore before any use of the derived values. `ROCM_VERSION`'s default lives in `versions/amd.mk` because the line selection below reads it during the parse pass; `engines/vllm/vllm.mk` consumes `LINE_IS_GOFORWARD`, so it is included after the pins.

### Line Selection

`ROCM_SERIES` is the first two dot-separated components of `ROCM_VERSION`. If it matches `GO_FORWARD_SERIES`, `LINE_IS_GOFORWARD := 1`; otherwise `LINE_IS_GOFORWARD := 0`. The Makefile passes `PYVER=$(GO_FORWARD_PY)` on the go-forward line and `PYVER=$(STABLE_PY)` on the stable line.

`GPU_TARGETS_ORIGIN` records where `GPU_TARGETS` came from (default, environment or command line) before the `ENABLE_CDNA` expansion, so recipe dispatch honours a `GPU_TARGETS` given on the command line or in the environment.

`engines/vllm/vllm.mk` turns the selected line into build args for `engines/vllm/Containerfile.rocm`:

- **Go-forward:** `TORCH_INDEX` (`GO_FORWARD_INDEX`), `TORCH_VERSION`, `TORCHVISION_VERSION`, `TORCHAUDIO_VERSION`, `TORCH_DEVICE_EXTRAS`, and for vLLM `FLASH_ATTN_WHL` and `AITER_WHL`. `make vllm` adds `VLLM_WHL` when a wheel is supplied, or the source-build args.
- **Stable:** `TORCH_INDEX` (`https://repo.amd.com/rocm/whl/<FAMILY>/`) plus `TORCH_VERSION`, `TORCHVISION_VERSION`, `TORCHAUDIO_VERSION`, and `FLASH_ATTN_WHL`; no device extras and no `AITER_WHL`.

`engines/vllm/torch-stack.sh` installs the torch stack for both lines (triton and device wheels resolved from torch's metadata, `--no-deps`, device wheels last, `torch/_rocm_init.py` deleted).

### Inspecting Resolved Values

`make -s print-<VAR>` prints any resolved variable (for example `make -s print-FAMILY`). `make -n <target>` prints the `podman build` command with every build arg.

---

## 4. Target Architecture Scopes

The build system targets AMD RDNA3, RDNA3.5, and RDNA4 graphics hardware. The scopes below apply to ROCm builds; a Vulkan image has no per-arch device code and ignores `GPU_TARGETS`. Defaults in `versions/amd.mk`:

```makefile
GPU_TARGETS   ?= gfx1100;gfx1150;gfx1151;gfx1201
CDNA_TARGETS  := gfx908;gfx90a;gfx942
ENABLE_CDNA   ?= 0
```

### SDK Family Derivation

`FAMILY` selects the TheRock SDK tarball and is derived from `GPU_TARGETS` (it can be overridden):

| `GPU_TARGETS` | `FAMILY` |
|---|---|
| `gfx1100`, `gfx1101`, `gfx1102` only | `gfx110X-all` |
| `gfx1200`, `gfx1201` only | `gfx120X-all` |
| `gfx1150` only | `gfx1150` |
| `gfx1151` only | `gfx1151` |
| anything else, or a mix of families | `multiarch` |

The default four-target set therefore fetches the `multiarch` tarball (9.41 GiB for `10.2.0`). Single-family sets fetch a family tarball (`gfx120X-all` 2.59 GiB, `gfx110X-all` 2.65 GiB, `gfx1150` 1.99 GiB, `gfx1151` 2.01 GiB). The family tarball scopes both device code and the rocBLAS/hipBLASLt kernels shipped in the SDK. The base build then deletes the per-arch kernel data (Tensile files, `.kpack` device code, MIOpen per-arch data) of every arch outside `GPU_TARGETS` in the same `RUN` that unpacks the tarball, so both `rocm-build` and `rocm-runtime` are scoped to `GPU_TARGETS`. The same `RUN` fails the build if any GPU target has zero rocBLAS kernel files, so pick a `FAMILY` whose tarball covers every target. On TheRock 10.x, rocBLAS device code is read from `/opt/rocm/.kpack/blas_lib_<arch>.kpack`, which the base keeps for `GPU_TARGETS`. Go-forward GA tarballs come from `stable.repo.amd.com/rocm/core/tarball/`, 10.x nightlies come from `nightly.repo.amd.com/rocm/core/tarball/`, `7.15` multiarch nightlies come from `rocm.nightlies.amd.com/tarball-multi-arch/`, and legacy `7.13` family tarballs come from `rocm.nightlies.amd.com/tarball/`.

### Architecture Target Definitions

| Target | Architecture | Commercial Hardware | Memory Model |
|---|---|---|---|
| `gfx1100` | RDNA3 | Radeon RX 7900 XTX / 7900 XT (Navi 31) | Discrete GDDR6 (up to 24 GB) |
| `gfx1150` | RDNA3.5 | Ryzen AI 9 HX 370 / Radeon 890M (Strix Point) | Unified LPDDR5x APU (up to 32 GB allocated) |
| `gfx1151` | RDNA3.5 | Ryzen AI Max+ 395 (Strix Halo) | Unified 256-bit LPDDR5x APU (up to 128 GB) |
| `gfx1201` | RDNA4 | Radeon AI PRO R9700 / RX 9070 (Navi 48) | Discrete GDDR6 (up to 32 GB) |
| `gfx908` | CDNA1 | Instinct MI100 | Discrete HBM2 (Opt-in via `ENABLE_CDNA=1`) |
| `gfx90a` | CDNA2 | Instinct MI210 / MI250X | Discrete HBM2e (Opt-in via `ENABLE_CDNA=1`) |
| `gfx942` | CDNA3 | Instinct MI300A / MI300X | Discrete HBM3 (Opt-in via `ENABLE_CDNA=1`) |

When `ENABLE_CDNA=1` is passed, `GPU_TARGETS` expands to include `$(CDNA_TARGETS)`, including when `GPU_TARGETS` is given on the command line. The list is sorted and deduplicated.

---

## 5. GitHub CI/CD Workflows

Three workflows exist.

1. **`check-updates.yml` (3-tier monitor and PR/issue bot):**
   - Runs daily at 05:23 UTC for Tiers 2 and 3, weekly on Mondays at 06:17 UTC for Tier 1 (off-minute crons avoid top-of-hour queue spikes), and on manual dispatch (`tier`: `all`, `1`, `2`, `3`; `dry_run`: boolean).
   - Uses stdlib-only `.github/scripts/check_updates.py` (no extra dependencies).
   - **Tier 1 (floating `master`/`main` engines):** compares `ggml-org/llama.cpp` (`master`), `leejet/stable-diffusion.cpp` (`master`), and `0xShug0/audio.cpp` (`main`) HEAD against GHCR `org.opencontainers.image.revision` labels for `llamacpp`, `llamacpp-vulkan`, `sdcpp`, `sdcpp-vulkan`, `audiocpp`, and `audiocpp-vulkan`; calls `build-and-release.yml` via `workflow_call` only for stale images.
   - **Tier 2 (independent pins):** checks Fedora 45 multi-arch index digests, Koji `MESA_SIGNING_KEY`-signed Mesa builds (requiring both `mesa-vulkan-drivers` and `mesa-filesystem`), Copr `abn/amd-npu` builds with succeeded `fedora-45-x86_64` chroots, PyPI wheels (`hrx-loom`, `infinity-emb`, `diffusers`, and `vllm-omni` within the same `major.minor` as `GO_FORWARD_VLLM_REF`), and `LUCEBOX_REF`. Runs `tests/make-matrix.sh` and opens or updates a single rolling PR on `chore/automated-pin-updates` (mints a short-lived org GitHub App token via `actions/create-github-app-token@v3` from `roundhouse-hostler` when `vars.ROUNDHOUSE_BOT_CLIENT_ID` and `secrets.ROUNDHOUSE_BOT_APP_PRIVATE_KEY` are configured so `pull_request` CI triggers automatically; falls back to `GITHUB_TOKEN`).
   - **Tier 3 (coupled stack):** checks TheRock ROCm SDK tarballs (`stable.repo.amd.com` for GA or `nightly.repo.amd.com` for nightlies, plus newer major series), `whl-next` PyTorch/torchvision/torchaudio, upstream vLLM releases, AMD prebuilt `vllm` and `amd-aiter` wheels, `vllm-omni` newer minor jumps, and FastFlowLM upstream vs Copr lag. `torch` minor bumps are held until newer `torchvision` and `torchaudio` wheels with the same `+rocm` suffix appear on `whl-next` and vLLM's `pyproject.toml` torch pin (when fetched) allows the new minor (held bumps appear only under *Held / Waiting on Upstream* in the workflow summary). FastFlowLM lag compares against Copr's latest succeeded build when newer than `FLM_VERSION`. Creates or updates a single open tracking issue when actionable findings exist, auto-closes it when none remain, and invokes `build-and-release.yml` with `llamacpp sdcpp audiocpp lucebox` for a new same-major ROCm SDK release when no `-rocm<ver>-` release exists yet.

2. **`build-on-pin-merge.yml` (rebuild on merged pin changes):**
   - Triggers on `push` to `main` touching `versions/common.mk`, `versions/amd.mk`, or `engines/lucebox/lucebox.mk` (skipped when the commit message contains `[skip build]`).
   - Runs `check_updates.py --mode affected-engines` against the git diff to ignore comment-only edits and map changed pins to the minimal set of affected engines (or `all` for `FEDORA_RUNTIME_BASE`, `FEDORA_VERSION`, `GO_FORWARD_VER`, `ROCM_VERSION`, or `GPU_TARGETS`).
   - Invokes `build-and-release.yml` via `workflow_call` (works with default `GITHUB_TOKEN`).

3. **`build-and-release.yml` (build and publish):**
   - Triggers: `workflow_dispatch`, `workflow_call`, `repository_dispatch` (`build-container-release`), and `v*` tags.
   - Dispatch inputs: `engine` (`llamacpp`, `llamacpp-vulkan`, `sdcpp`, `sdcpp-vulkan`, `audiocpp`, `audiocpp-vulkan`, `flm`, `flm-xrt`, `vllm`, `vllm-omni`, `pytorch`, `infinity`, `diffusers`, `diffusers-video`, `lucebox`, `loom`, `loom-vulkan`, or `all`, which builds all seventeen), `rocm_version`, `gpu_targets`, `mesa_version`, `flm_version`, `hrx_version`, and `xrt_version` (default to the `versions/` values), `source_ref` (llama.cpp ref for both backends), `publish_release`, `publish_images`.
   - Dispatch payload: `client_payload` carries `rocm_version`, `engine` (may be a space-separated list), and `source_ref`.
   - `resolve` validates every input against an anchored single-line pattern (`source_ref` cannot start with `-`), splits the requested engines into `non_rocm_matrix` and `rocm_matrix` (co-locating `infinity`, `diffusers`, and `diffusers-video` with `pytorch`, and `vllm-omni` with `vllm`, to reuse the local base image), and computes the release tag and stack metadata.
   - `bases` and `non-rocm-engines` run in parallel after `resolve`. `bases` fetches the ROCm SDK tarball, runs `make bases`, removes `therock/dist/*.tar.gz`, and pushes `rocm-build` and `rocm-runtime` to `ghcr.io/<owner>`. Each `non-rocm-engines` matrix leg (`llamacpp-vulkan`, `sdcpp-vulkan`, `audiocpp-vulkan`, `flm`, `flm-xrt`, `loom`, `loom-vulkan`) builds on the digest-pinned Fedora bases (`llamacpp-vulkan` builds `serve`, `bench`, and `video`; `loom` and `loom-vulkan` build both `serve` and `import`), pushes its images, and uploads SBOMs.
   - `rocm-engines` runs after `bases` with one parallel matrix leg per ROCm engine (`llamacpp`, `sdcpp`, `audiocpp`, `pytorch`, `vllm`, `lucebox`). Each leg pulls `rocm-build` and `rocm-runtime` from GHCR (or builds them locally when `publish_images` is `false`), builds its engine (`llamacpp` builds `serve`, `bench`, and `video` plus `make portable-tarball`; `vllm` builds `vllm` and `vllm/video`), pushes to GHCR, and uploads SBOMs and tarballs.
   - Concurrency and cancellation: `ci.yml` groups by PR number or ref and cancels superseded `pull_request` runs while keeping `main` pushes running (`cancel-in-progress: false`). In `build-and-release.yml`, `bases`, `non-rocm-engines`, and `rocm-engines` serialize publishing runs per target/engine (`cancel-in-progress: false`) and isolate dry-runs (`publish_images=false`) with `cancel-in-progress: true`; `release` serializes per `release_tag` with `cancel-in-progress: false`.
   - Freshness and tag protection (`.github/scripts/check_release_freshness.py`): uses globally monotonic `(run_id, run_attempt)` plus git commit ancestry (not `run_number`, since `build-and-release.yml` is invoked via `workflow_call` from multiple workflows). Image builds inject `dev.backshop.ci.{run_id,run_attempt,repo_sha}` via `PODMAN_BUILD_ARGS` without modifying `org.opencontainers.image.revision` (which records the upstream source commit for `check_updates.py`). Before every `podman push`, `--mode oci-push` inspects the remote GHCR manifest/config labels and skips stale pushes (exit 2) while failing closed on registry/API errors (exit 1). In `release`, notes embed `<!-- release-metadata: run_id=... run_attempt=... repo_sha=... -->`, `--mode release` skips stale release tag updates (checking metadata and peeled git tag ancestry) and guards `make_latest` across tags and non-default refs, and `softprops/action-gh-release` (pinned to commit SHA v3.0.6) receives `make_latest` from the guard.
   - Runner setup is shared via `.github/actions/setup-podman`, which frees root disk space, points rootless Podman `graphroot` at `/mnt/containers/storage`, and logs in to `ghcr.io` with `GITHUB_TOKEN` (`packages: write`).
   - `release` downloads all matrix artifacts, flattens nested subdirectories (`sbom/`, `dist/`) into `release-assets/` (failing on duplicate filenames), checks release freshness, and publishes one GitHub Release via `softprops/action-gh-release` when `publish_release` is `true` and the guard allows it.
   - Release tag: `backshop-YYYY-MM-DD` when `engine=all`, or `<engines>-<ref>[-rocm<ver>-<arch>][-mesa<mesa-ver>][-flm<flm-ver>[-hrx<hrx-ver>][-xrt<xrt-ver>]]` for targeted builds; the release notes list the ROCm version and targets, the Mesa version, the FastFlowLM, hrx, and XRT builds, or any of them.

```mermaid
sequenceDiagram
    participant CI as GitHub Actions Runner
    participant Dist as AMD Release Tarballs
    participant Podman as Podman Builder
    participant DistDir as dist/ Release Assets
    participant Release as GitHub Release

    CI->>CI: Free runner disk, configure Podman storage
    CI->>Dist: make rocm-fetch (SDK tarball, ROCm engines only)
    CI->>Podman: make bases (rocm-build and rocm-runtime, ROCm engines only)
    CI->>Podman: make <engine> SBOM=1 (per engine)
    Podman->>CI: SBOM sidecars (CycloneDX and SPDX)
    CI->>Podman: make portable-tarball (llama.cpp only)
    CI->>DistDir: .tar.gz and .sha256
    CI->>Release: Upload tarball, checksum, SBOMs
```

Released assets are the ROCm llama.cpp portable tarball with its `.sha256`, and the SBOMs for every engine image built, including the Vulkan image. The multiarch default on a GitHub-hosted runner has not been exercised in CI and may exceed the runner's disk even after cleanup.

### Quality Gate

`make check` runs the pre-commit hooks: hygiene hooks, shellcheck, hadolint (rules in `.hadolint.yaml`), actionlint, the make dry-run matrix (`tests/make-matrix.sh`), unit tests (`tests/test_check_updates.py`, `tests/test_release_freshness.py` via `release-freshness-tests`, and `engines/diffusers/tests/test_diffusers_serve.py`), the docs `no-em-dash` and `no-absolute-home` hooks, and `okf validate`. `make test` runs `okf validate` and the make matrix.

The matrix is hermetic: it unsets the pins and every caller-facing knob (including `TRITON_CACHE`, `EXTRA_ARGS`, `PODMAN_RUN_ARGS` and `PODMAN_BUILD_ARGS`), puts `git` and `podman` stubs on `PATH`, and so needs no network, GPU or images. It moves a developer's `local.mk` aside and restores it, writes a temporary one to check the personal-override hook, fabricates an empty SDK tarball for the base targets, and asserts the tag grammar (`local.mk` registry, lucebox fork slug), the escape hatches (spaces included), recipe dispatch (`REF` for vLLM, caller CMake args kept, no `PORTABLE_BINARIES`), the shared ROCm run flags, the v0.26.0 cache-bust tag and recipe `GPU_TARGETS` under `ENABLE_CDNA`.

### Portable Bundle Checks

`make portable-tarball` verifies the bundle twice: pass 1 resolves every dependency in a plain `fedora-minimal` container, and pass 2 asserts that every library the bundle carries resolves from inside the bundle when run in the `rocm-runtime` base. See [Standalone Portable Bundle Extraction](../guides/portable-tarballs.md).
