---
type: Architecture
title: "Backend Build Graph: ROCm, Vulkan and the NPU"
description: How the ROCm (HIP) and Vulkan (Mesa RADV) llama.cpp images and the FastFlowLM XDNA2 NPU image are built, what each one ships, how they are tagged and labelled, and how the GPU backends are compared.
status: stable
tags: [architecture, backends, rocm, vulkan, mesa, radv, llamacpp, npu, fastflowlm]
---

# Backend Build Graph: ROCm, Vulkan and the NPU

llama.cpp is built for two AMD GPU backends. `make llamacpp` takes `BACKEND=rocm` (the default) or `BACKEND=vulkan`; both read the same `REF`, `LLAMACPP_REPO` and `VARIANT`, so the two images of one ref are built from the same source. `make sdcpp` follows the same dual-backend pattern (`BACKEND=rocm|vulkan`) for `stable-diffusion.cpp`, as does `make audiocpp` for `audio.cpp`. vLLM and Lucebox are ROCm only. The scope decision is [ADR 0006](../adr/0006-vulkan-backend-and-amd-enablement-scope.md). FastFlowLM for the XDNA2 NPU is described in section 6, and HRX Loom (`BACKEND=rocm|vulkan`) is described in section 7.

## 1. Build Graph

```mermaid
flowchart TD
    REF[["REF, LLAMACPP_REPO, VARIANT<br/>(engines/llamacpp/llamacpp.mk)"]]

    subgraph ROCM["BACKEND=rocm"]
        FM["fedora-minimal:45@digest"] --> RB["rocm-build<br/>TheRock SDK + amdclang++"]
        FM --> RR["rocm-runtime<br/>slim ROCm closure"]
        T[("TheRock SDK tarball")] -. "unpack, scoped to GPU_TARGETS" .-> RB
        RB --> LB["engines/llamacpp/Containerfile.rocm: build<br/>GGML_HIP=ON, per-arch device code"]
        LB -- "COPY binaries" --> LS["serve / bench<br/>llamacpp:rocm{ver}-{arch}-{ref}"]
        RR --> LS
    end

    subgraph VK["BACKEND=vulkan"]
        FD["fedora:45@digest"] --> VB["engines/llamacpp/Containerfile.vulkan: build<br/>GGML_VULKAN=ON, SPIR-V shaders"]
        FD --> MS["mesa stage (never shipped)<br/>signed Koji RPMs for MESA_VERSION"]
        K[("Koji: mesa-vulkan-drivers<br/>mesa-filesystem")] -. "rpmkeys --checksig" .-> MS
        FMD["fedora-minimal:45@digest"] --> VS["serve / bench<br/>llamacpp:vulkan-mesa{ver}-{ref}"]
        MS -- "bind mount, install" --> VS
        VB -- "COPY binaries" --> VS
    end

    REF --> LB
    REF --> VB
    LS --> AB{{"make bench/ab<br/>llama-bench on both"}}
    VS --> AB
```

## 2. The Two Images

| | ROCm (`engines/llamacpp/Containerfile.rocm`) | Vulkan (`engines/llamacpp/Containerfile.vulkan`) |
|---|---|---|
| **Build base** | `rocm-build:<ver>-<arch>` (TheRock SDK on digest-pinned `fedora-minimal:45`) | `fedora:45`, pinned by digest (`FEDORA_BUILD_BASE`) |
| **Runtime base** | `rocm-runtime:<ver>-<arch>` (on digest-pinned `fedora-minimal:45`) | `fedora-minimal:45`, pinned by digest (`FEDORA_RUNTIME_BASE`) |
| **GPU code** | HIP device code compiled for each `GPU_TARGETS` entry | SPIR-V shaders, compiled by the driver at run time for any GPU |
| **Driver stack in the image** | ROCm runtime: HIP, comgr, rocBLAS, `.kpack` | Mesa RADV (`mesa-vulkan-drivers`) and the Vulkan loader; no ROCm |
| **Driver pin** | `ROCM_VERSION` | `MESA_VERSION`, one signed Koji build |
| **Device nodes** | `/dev/kfd` and `/dev/dri` | `/dev/dri` only, with `--group-add keep-groups` (needs crun) |
| **Device selection** | `HIP_VISIBLE_DEVICES` | `GGML_VK_VISIBLE_DEVICES` |
| **Binaries** | serve: `llama-server`, `llama-cli`, `llama-quantize`, `llama-perplexity`, `llama-bench`; bench adds `llama-batched-bench` | the same |
| **Image size** | 1.18 GB (gfx1150 serve) | 1.08 GB (bench, b11515, Mesa 26.2.3); most of it is Mesa's LLVM dependency |
| **Portable tarball** | yes (`make portable-tarball`) | no: the driver is the host's Mesa, not a bundled closure |

Both builds clone the repository, fetch the ref (branch, tag, PR ref such as `pull/123/head`, or commit), and reuse the source layer while `CACHEBUST` (the ref's commit, resolved on the host) is unchanged. Both write the full commit to `/etc/llamacpp-build-sha`.

## 3. Mesa Pin

The Vulkan image's behaviour depends on Mesa as much as on llama.cpp: a Mesa mismatch has been seen to drop llama.cpp to the CPU without an error. Mesa is therefore pinned and recorded:

- `MESA_VERSION` in `versions/common.mk` names one Fedora build (`26.3.3-1.fc45`). The `mesa` stage downloads `mesa-vulkan-drivers` and `mesa-filesystem` of that build from Koji's signed directory (`MESA_SIGNING_KEY`), imports the Fedora release key and checks each RPM with `rpmkeys -Kv --define '_pkgverify_level all'`: rpm 6 verifies only digests by default, so the level is forced, and the stage requires exactly two RPMs, each with a valid signature by `MESA_SIGNING_KEY`. It also fails when `MESA_VERSION` is malformed or the build is not for the base's Fedora release. The image is x86_64 only (the Koji arch path and the RADV manifest `radeon_icd.x86_64.json`, whose presence the `serve` stage asserts).
- The `serve` stage installs those RPMs through a bind mount (they never reach a layer as files), resolves their dependencies (LLVM, SPIR-V Tools, libdrm) from the Fedora repositories, and asserts the installed `mesa-vulkan-drivers` version equals `MESA_VERSION`.
- A newer Mesa is a different `MESA_VERSION`, for example an updates-testing build: `make llamacpp BACKEND=vulkan MESA_VERSION=26.3.3-1.fc45`. The tag carries the Mesa version, so both images coexist.
- `mesa-vulkan-drivers` also ships lavapipe, a CPU Vulkan driver. The image sets `VK_DRIVER_FILES` to the RADV manifest only, so a RADV failure shows up as "no Vulkan devices" instead of a silent run on lavapipe.

## 4. Tags and Labels

```text
localhost/llamacpp:rocm<rocm-ver>-<arch>[-<fork>]-<ref>[-bench]
localhost/llamacpp:vulkan-mesa<mesa-ver>[-<fork>]-<ref>[-bench]
```

The Vulkan image carries these labels:

| Label | Value |
|---|---|
| `org.opencontainers.image.version` | the llama.cpp ref as given (`REF`) |
| `org.opencontainers.image.revision` | the full commit the ref resolved to on the host (annotated tags peeled); the build fails if the checked-out commit differs or the fetch fails. A ref the host cannot resolve fails the build unless `ALLOW_UNRESOLVED=1`, which labels it `unresolved` (`/etc/llamacpp-build-sha` still has the full commit) |
| `mesa.version` | `MESA_VERSION` |
| `llamacpp.backend` | `vulkan` |

## 5. Comparing the Backends

`make bench/ab REF=<ref> MODEL=<rel.gguf>` uses (or builds) the bench image of each backend at that ref and runs `llama-bench` on each against the same model, with a per-backend micro-batch sweep, after recording the host conditions that move results. See [Backend A/B Benchmarking](../guides/backend-ab-benchmark.md).

## 6. The NPU Image (FastFlowLM)

`make flm` (`FLM_RUNTIME=hrx` default, or `FLM_RUNTIME=xrt` / `make flm/xrt`) builds `engines/flm/Containerfile.npu`: FastFlowLM on the AMD XDNA2 NPU. It has no llama.cpp, no GPU code and no kernel driver (the host's in-tree `amdxdna` is the driver). It uses the same two digest-pinned Fedora bases as the Vulkan image. The scope decision is [ADR 0007](../adr/0007-fastflowlm-npu-image.md); operation is in [FastFlowLM on the XDNA2 NPU](../guides/fastflowlm-npu.md).

```mermaid
flowchart TD
    FD["fedora:45@digest"] --> CK["copr-key stage (never shipped)<br/>fingerprint check against COPR_KEY_FPR"]
    K[("COPR_KEY_FPR<br/>versions/amd.mk")] -. "must match the fetched key" .-> CK
    CK --> CS["copr stage<br/>signed hrx RPMs"]
    CK --> CX["copr-xrt stage<br/>signed xrt RPMs"]
    C[("Copr abn/amd-npu:<br/>fastflowlm, fastflowlm-hrx, hrx,<br/>fastflowlm-xrt, xrt-*")] -. "pinned builds" .-> CS
    C -. "pinned builds" .-> CX
    FMD["fedora-minimal:45@digest"] --> FS["serve<br/>flm:{flm-ver}-hrx{hrx-ver}"]
    FMD --> FX["serve-xrt<br/>flm:{flm-ver}-xrt{xrt-ver}"]
    CS -- "bind mount, install" --> FS
    CX -- "bind mount, install, ldconfig" --> FX
    H[/"host: amdxdna driver,<br/>/dev/accel/accel0, memlock unlimited"/] -. "run time" .-> FS
    H -. "run time" .-> FX
```

| | `FLM_RUNTIME=hrx` (`serve`, default) | `FLM_RUNTIME=xrt` (`serve-xrt`, `make flm/xrt`) |
|---|---|---|
| **Packages** | `fastflowlm` and `fastflowlm-hrx` (`FLM_VERSION`), `hrx` (`HRX_VERSION`) | `fastflowlm` and `fastflowlm-xrt` (`FLM_VERSION`), `xrt-base`, `xrt-npu`, and `xrt-plugin-amdxdna` (`XRT_VERSION`) |
| **Verification** | `copr-key` verifies `COPR_KEY_FPR`; `copr` checks 3 RPMs with `rpmkeys -Kv` (`_pkgverify_level all`); `serve` asserts versions, low 64-bit key id, zero XRT packages, and `/usr/bin/flm` -> `/usr/bin/flm-hrx` | `copr-key` verifies `COPR_KEY_FPR`; `copr-xrt` checks 5 RPMs with `rpmkeys -Kv` (`_pkgverify_level all`); `serve-xrt` asserts versions, low 64-bit key id, zero hrx packages, `/usr/bin/flm` -> `/usr/bin/flm-xrt`, and `ldd` cleanly resolves binary and `/usr/lib64/flm/xrt/*.so` |
| **Runtime** | minimal `hrx` path only, no XRT (`241 MB`) | full XRT user space under `/opt/xilinx/xrt/lib64/` via `ldconfig` (`482 MB`) |
| **Devices** | `/dev/accel/accel0`, `--ulimit memlock=-1:-1`, `--group-add keep-groups` for the render group | same host accel contract |
| **Models** | host directory mounted read-only at `/flm/models`; `FLM_MODEL_PATH=/flm` | same model contract |
| **Tag** | `localhost/flm:<flm-ver>-hrx<hrx-ver>` | `localhost/flm:<flm-ver>-xrt<xrt-ver>` |
| **Labels** | `org.opencontainers.image.version`, `flm.version`, `hrx.version`, `flm.backend=npu`, `flm.runtime=hrx`, `copr.key-fingerprint` | `org.opencontainers.image.version`, `flm.version`, `xrt.version`, `flm.backend=npu`, `flm.runtime=xrt`, `copr.key-fingerprint` |
| **Not here** | remaining audio/speech engines (whisper, Kokoro): a separate engines project builds them on these base images (`stable-diffusion.cpp` builds here via `engines/sdcpp/`, and `audio.cpp` via `engines/audiocpp/`) | same scope boundary |

## 7. HRX Loom (`engines/loom/`)

`make loom` builds HRX Loom (`hrx-loom`) for two GPU backends on the same digest-pinned Fedora bases (`FEDORA_BUILD_BASE` and `FEDORA_RUNTIME_BASE` in `versions/common.mk`):

- **`BACKEND=rocm` (`engines/loom/Containerfile.rocm`, default):** runs on AMD GPUs using the `libamdf` runtime bundled inside `libiree.so`, talking directly to `/dev/kfd` and `/dev/dri`. No ROCm SDK installation is required and `GPU_TARGETS` is not a build input because Loom JIT-compiles `.loom` programs at load time via `libloomc.so`.
- **`BACKEND=vulkan` (`engines/loom/Containerfile.vulkan`):** installs the same Koji-pinned, signature-verified Mesa RADV build (`MESA_VERSION`, `MESA_KOJI`, `MESA_SIGNING_KEY`) and `vulkan-loader` as `engines/llamacpp/Containerfile.vulkan`. `VK_DRIVER_FILES` is restricted to `/usr/share/vulkan/icd.d/radeon_icd.x86_64.json` so lavapipe never runs silently on CPU.

Both Containerfiles verify the downloaded PyPI wheel against `LOOM_WHL_SHA256` and assert its `METADATA` version equals `LOOM_VERSION` in a never-shipped `wheel` stage. `VARIANT=serve` (default) unpacks only the native ELF binaries and shared libraries (`loom-serve`, `amdf-info`, `loom-run`, `loom-compile`, `libiree.so`, `libloomc.so`) into `/usr/local/bin` with zero Python runtime dependency. `VARIANT=import` (`make loom/import`) layers Python and `hrx-loom[hf]` (`loom-fetch` and `huggingface_hub`) into `/opt/loom-venv` and symlinks the native binaries back to `/usr/local/bin` to avoid duplicating the 49 MB payload.

| | ROCm (`Containerfile.rocm`) | Vulkan (`Containerfile.vulkan`) |
|---|---|---|
| **Bases** | `FEDORA_BUILD_BASE` / `FEDORA_RUNTIME_BASE` | `FEDORA_BUILD_BASE` / `FEDORA_RUNTIME_BASE` |
| **Driver stack** | Bundled `libamdf` (no ROCm SDK) | Koji-pinned Mesa RADV + `vulkan-loader` (`VK_DRIVER_FILES` pinned) |
| **Device nodes** | `/dev/kfd` and `/dev/dri` | `/dev/dri` only, `--group-add keep-groups` |
| **Device URI** | `amdgpu://0` (or `rdna://0`, `amdf-info` reports exact identities) | `vulkan://0` |
| **Tags** | `localhost/loom:rocm-<ver>[-import]` | `localhost/loom:vulkan-mesa<mesa>-<ver>[-import]` |
| **Labels** | `loom.backend=rocm`, `loom.version`, `loom.wheel-sha256` | `loom.backend=vulkan`, `loom.version`, `loom.wheel-sha256`, `mesa.version` |

## 8. Related Pages

- [Shared ROCm SDK Base Lineage](base-lineage.md)
- [Inference Runtimes Architecture & Trade-offs](inference-runtimes.md)
- [ADR 0006: Vulkan Backend and AMD Enablement Scope](../adr/0006-vulkan-backend-and-amd-enablement-scope.md)
- [ADR 0007: FastFlowLM Image for the XDNA2 NPU](../adr/0007-fastflowlm-npu-image.md)
- [FastFlowLM on the XDNA2 NPU](../guides/fastflowlm-npu.md)
