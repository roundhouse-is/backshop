---
type: Reference
title: Runtime & Build Environment Variables Inventory
description: Reference dictionary of container build arguments and runtime environment variables for ROCm, Vulkan (Mesa RADV), the FastFlowLM NPU image, PyTorch, vLLM, and llama.cpp.
status: stable
tags: [reference, environment, configuration, build-args, runtime, rocm, vulkan]
---

# Runtime & Build Environment Variables Inventory

This reference provides a comprehensive dictionary of build-time arguments (`ARG`) and run-time environment variables (`ENV`) used across the image collection.

---

## 1. Build-Time Inputs

`versions/common.mk` owns the vendor-neutral pins (Fedora, the digest-pinned bases, Mesa) and `versions/amd.mk` owns the AMD ones (ROCm SDK, GPU targets, both torch lines, XDNA). The Containerfiles carry no pin defaults, so images are built through `make`, which passes each value as a `--build-arg`. Each engine directory is also its own build context and carries the assets its build reads, so the same image can be built with `podman build --file engines/<engine>/Containerfile.<backend> engines/<engine>`. `make -s print-<VAR>` prints a resolved make variable and `make -n <target>` shows the full `podman build` command.

A gitignored `local.mk` in the repository root is read before `versions/` when it exists, for personal defaults that must not be committed. Assign with `:=` or `?=`; both reach the `?=` pins, and everything derived (the ROCm/torch line, `FAMILY`) follows. A command-line or environment value still wins over `local.mk`, and a `:=` there beats an exported variable.

### 1.1 Make Variables

| Variable | Default | Used by | Purpose |
|---|---|---|---|
| `ROCM_VERSION` | `10.2.0` (from `versions/amd.mk`) | All | ROCm SDK version. Selects the go-forward or stable torch line by series (`7.15` and `10.x` are go-forward), names the base images (`rocm-build:<ver>-<arch>`, `rocm-runtime:<ver>-<arch>`), and names the SDK tarball. |
| `IMAGE_REGISTRY` | `localhost` | Every build, run and clean target | Registry prefix of every image name. The defaults are unchanged at `localhost`; point it at a registry to retag and publish without touching tags. |
| `GPU_TARGETS` | `gfx1100;gfx1150;gfx1151;gfx1201` (from `versions/amd.mk`) | All | Semicolon-delimited GPU targets compiled into binaries and used to scope rocBLAS, hipBLASLt, and the torch device wheels. `ENABLE_CDNA=1` adds `gfx908;gfx90a;gfx942`. |
| `FAMILY` | Derived from `GPU_TARGETS` | `rocm-fetch`, `bases`, stable torch index | TheRock SDK tarball family: `gfx110X-all`, `gfx120X-all`, `gfx1150`, `gfx1151`, or `multiarch` for any other or mixed set. Overridable. |
| `BACKEND` | `rocm` | `llamacpp`, `sdcpp`, `audiocpp`, `loom`, `run`, `portable-tarball` | GPU backend: `rocm` builds `Containerfile.rocm` (ROCm bases for llama.cpp, stable-diffusion.cpp, and audio.cpp, bundled `libamdf` for Loom); `vulkan` builds `Containerfile.vulkan` (Koji-pinned Mesa RADV, no ROCm). Any other value is refused. `portable-tarball` refuses `vulkan`. llama.cpp recipes always build `rocm`. |
| `ALLOW_UNRESOLVED` | `0` | `llamacpp`, `sdcpp`, `audiocpp` (`BACKEND=vulkan`) | `1` builds a ref the host cannot resolve to a full commit (a short SHA, or offline) and labels the image `unresolved`. By default such a build fails. A ref starting with `-` is always refused. |
| `MESA_VERSION` | `26.3.3-1.fc45` (from `versions/common.mk`) | `llamacpp`, `sdcpp`, `audiocpp`, `loom` (`BACKEND=vulkan`) | Fedora version-release of the Mesa build installed from Koji's signed RPMs; names the Vulkan image tag (`vulkan-mesa<ver>`) and its `mesa.version` label. Any signed build of the same Fedora release builds a newer-Mesa variant. |
| `MESA_CACHE` | `.cache/mesa` under the repository | `run` (`BACKEND=vulkan`) | Host directory for Mesa's shader cache, mounted at `/var/cache/mesa` with `MESA_SHADER_CACHE_DIR` pointing at it. A make variable, not a container `ENV`. |
| `FLM_RUNTIME` | `hrx` | `flm`, `run` (`BACKEND=npu`), `flm/run`, `bench/npu` | Selects the NPU user-space runtime: `hrx` (`serve` target, zero-XRT default) or `xrt` (`serve-xrt` target / `make flm/xrt`). Any other value is refused. |
| `FLM_VERSION`, `HRX_VERSION`, `XRT_VERSION` | `1.0.17-1.fc45`, `0.3.0-8.fc45`, `2.28.58-1.fc45` (from `versions/amd.mk`) | `flm`, `flm/xrt` | Exact Copr builds of `fastflowlm`/`fastflowlm-hrx`/`fastflowlm-xrt` (`FLM_VERSION`), `hrx` (`HRX_VERSION`), and `xrt-base`/`xrt-npu`/`xrt-plugin-amdxdna` (`XRT_VERSION`). They name the image tag (`flm:<flm>-hrx<hrx>` or `flm:<flm>-xrt<xrt>`) and its labels. Must be builds for the base's Fedora release. |
| `FLM_IMG` | `localhost/flm:<flm>-hrx<hrx>` (`FLM_RUNTIME=hrx`) or `localhost/flm:<flm>-xrt<xrt>` (`FLM_RUNTIME=xrt`) | `flm`, `flm/xrt`, `run`, `bench/npu` | The FastFlowLM image built by `make flm` / `make flm/xrt` and run by `make run BACKEND=npu`. |
| `LOOM_VERSION`, `LOOM_WHL_URL`, `LOOM_WHL_SHA256` | `0.3.0`, PyPI wheel URL, pinned SHA256 (from `versions/amd.mk`) | `loom` | Pinned `hrx-loom` `manylinux_2_39_x86_64` wheel downloaded and verified by SHA256 in the `wheel` stage. |
| `LOOM_VARIANT` | `$(VARIANT)` (`serve`) | `loom` | `serve` builds the minimal native-only runtime; `import` (`make loom/import`) adds Python and `hrx-loom[hf]` (`loom-fetch`). |
| `LOOM_IMG` | `localhost/loom:rocm-<ver>[-import]` or `localhost/loom:vulkan-mesa<mesa>-<ver>[-import]` | `loom`, `loom/run` | The HRX Loom image built by `make loom` and run by `make loom/run`. |
| `LOOM_DEVICE` | `amdgpu://$(DEVICE)` (`rocm`) or `vulkan://$(DEVICE)` (`vulkan`) | `loom/run` | HAL device URI passed to `loom-serve --device=...` (for example `amdgpu://0?completion_spin_ns=4294967295`). |
| `FLM_TAG` | `llama3.2:1b` | `run` (`BACKEND=npu`), `bench/npu` | The FastFlowLM model tag to serve. |
| `NPU_MODELS` | `~/.config/flm/models` | `run` (`BACKEND=npu`), `bench/npu` | Host directory with one directory per model, mounted read-only at `/flm/models`. |
| `NPU_DEVICE` | `/dev/accel/accel0` | `run` (`BACKEND=npu`), `bench/npu` | The XDNA2 accel node passed to the container. Checked before the run; a missing node stops with a message naming the `amdxdna` driver. |
| `WITH_VULKAN`, `BENCH_RUNS`, `BENCH_TOKENS`, `BENCH_NPU_DIR` | `0`, `3`, `128`, `bench-results/npu` | `bench/npu` | `WITH_VULKAN=1` also runs `llama-bench` in the Vulkan bench image (`REF`, `MODELS`, `MODEL`) on the iGPU, alone and beside the NPU. The others set the number of timed requests, the tokens each generates, and where results go. |
| `AB_ROCM_IMG`, `AB_VULKAN_IMG` | the bench image of each backend at `REF` | `bench/ab` | Images compared; a missing one is built with `make llamacpp/bench`. |
| `AB_UBATCH`, `ROCM_UBATCH`, `VULKAN_UBATCH` | `256,512,1024` | `bench/ab` | Micro-batch sweep (`llama-bench -ub`), shared or per backend. |
| `AB_BENCH_ARGS` | `-p 512 -n 128 -d 0,4096,16384 -r 3` | `bench/ab` | The other `llama-bench` arguments, identical for both backends. |
| `AB_COOLDOWN`, `AB_DIR` | `10`, `bench-results` | `bench/ab` | Seconds between the runs; output root (git-ignored). |
| `VK_DEVICE` | `DEVICE` | `bench/ab` | `GGML_VK_VISIBLE_DEVICES` for the Vulkan run (`DEVICE` is the HIP index). |
| `VARIANT` | `serve` | `llamacpp`, `vllm`, `diffusers`, `loom` | Shared variant selector. For `llamacpp`: `serve` builds the serve stage; `bench` adds `llama-bench` and `llama-batched-bench` (`LLAMA_BENCH_TARGETS`) with `-bench`; `video` layers `ffmpeg-free` onto `serve` with `-video`. It does not enable `LLAMA_BUILD_EXAMPLES`. Also feeds `VLLM_VARIANT`, `DIFFUSERS_VARIANT`, and `LOOM_VARIANT`. |
| `REF` | `master` | `llamacpp` | Branch, tag, PR ref (for example `pull/123/head`), or commit SHA of the llama.cpp source. |
| `LLAMACPP_REPO` | `ggml-org/llama.cpp` | `llamacpp` | Repository as `owner/repo` or any git URL. |
| `SDCPP_REPO` / `SDCPP_REF` | `leejet/stable-diffusion.cpp` / `master` | `sdcpp`, `sdcpp/run` | Repository (`owner/repo` or any git URL) and commit SHA, tag or branch of `stable-diffusion.cpp`. Non-default repositories include a `<owner>-<repo>` slug before the ref. |
| `SD_EXTRA_CMAKE_ARGS` | empty | `sdcpp` | Extra CMake flags appended to `engines/sdcpp/Containerfile.*`. |
| `SDCPP_IMG` | `localhost/sdcpp:<backend-tag>[-<fork>]-<ref>` | `sdcpp`, `sdcpp/run` | Image built by `make sdcpp` and used as the default for `make sdcpp/run`. |
| `AUDIOCPP_REPO` / `AUDIOCPP_REF` | `0xShug0/audio.cpp` / `main` | `audiocpp`, `audiocpp/run` | Repository (`owner/repo` or any git URL) and commit SHA, tag or branch of `audio.cpp`. Non-default repositories include a `<owner>-<repo>` slug before the ref. |
| `AUDIOCPP_MODEL_SET` / `AUDIOCPP_MODELS` | `full` / empty | `audiocpp` | Upstream model composite (`full`, `core`, or `custom`) and comma/semicolon-separated model list when `AUDIOCPP_MODEL_SET=custom`. |
| `AUDIOCPP_EXTRA_CMAKE_ARGS` | empty | `audiocpp` | Extra CMake flags appended to `engines/audiocpp/Containerfile.*` (for example `-DGGML_HIP_NO_VMM=OFF` on dGPU-only ROCm builds or `-DENGINE_ENABLE_CUDA_GRAPHS=OFF` on UMA iGPUs). |
| `AUDIOCPP_IMG` | `localhost/audiocpp:<backend-tag>[-<fork>]-<ref>` | `audiocpp`, `audiocpp/run` | Image built by `make audiocpp` and used as the default for `make audiocpp/run`. |
| `AUDIOCPP_FAMILY` / `AUDIOCPP_CONFIG` | empty / empty | `audiocpp/run` | Model family passed with `--family` when using `MODEL=`, or JSON config path under `MODELS` passed with `--config`. |
| `VLLM_VARIANT` | `$(VARIANT)` (`serve`) | `vllm`, `vllm/video` | Selects `vllm` (`serve`) or `vllm-video` (`video`, layering `ffmpeg-free`, `av`, and `opencv-python-headless` with `-video`). Rejected when `WITH_VLLM=0`. |
| `VLLM_REPO` / `VLLM_REF` | `vllm-project/vllm` / empty | `vllm` | Repository (`owner/repo` or any git URL) and ref. Setting `VLLM_REF` or a non-default repository builds vLLM from source in the `wheel-src` stage. |
| `VLLM_VERSION` | empty | `vllm` | `0.26` builds `v0.26.0` from source (tag suffix `-vllm0.26`); it is the only lane value. Empty uses the pins in `versions/amd.mk`. |
| `VLLM_SOURCE` | `auto` | `vllm` | `auto` builds the `closure` stage with the candidate wheel (`VLLM_WHL`, else `GO_FORWARD_VLLM_WHL`) first; if `engines/vllm/vllm-check.py` accepts it, the runtime image is built from the wheel, otherwise `GO_FORWARD_VLLM_REF` is compiled from source. With no wheel pinned, the build compiles `GO_FORWARD_VLLM_REF` directly. The stable line has no candidate and compiles `STABLE_VLLM_REF`. `prebuilt` forces the wheel (the check still fails the build if invalid); `source` forces compiling. `VLLM_REF`, a non-default `VLLM_REPO` or `VLLM_VERSION=0.26` always build from source. |
| `VLLM_WHL` | empty | `vllm` | URL of a built vLLM wheel to install instead of compiling. Build one with `make vllm-wheel`; a hosted copy can be pinned here or in `local.mk` (`GO_FORWARD_VLLM_WHL`), and `auto` still runs the ABI and device-code check on it. |
| `VLLM_OMNI_VERSION`, `VLLM_OMNI_WHL_URL`, `VLLM_OMNI_WHL_SHA256` | `0.36.0rc1`, PyPI wheel URL, pinned SHA256 (from `versions/amd.mk`) | `vllm-omni` | Pinned `vllm-omni` wheel layered onto `vllm` (`make vllm-omni`). |
| `VLLM_OMNI_BASE_IMG`, `VLLM_OMNI_IMG` | `$(IMAGE_REGISTRY)/vllm:$(ROCM_TAG)`, `$(IMAGE_REGISTRY)/vllm-omni:$(VLLM_OMNI_VERSION)-$(ROCM_TAG)` | `vllm-omni`, `vllm-omni/run` | Base `vllm` image and output tag for `vllm-omni`. |
| `DIFFUSERS_VERSION`, `DIFFUSERS_WHL_URL`, `DIFFUSERS_WHL_SHA256` | `0.43.0`, PyPI wheel URL, pinned SHA256 (from `versions/amd.mk`) | `diffusers` | Pinned `diffusers` wheel layered onto `pytorch` (`make diffusers`, `make diffusers/video`). |
| `DIFFUSERS_VARIANT`, `DIFFUSERS_BASE_IMG`, `DIFFUSERS_IMG` | `$(VARIANT)` (`serve`), `$(IMAGE_REGISTRY)/pytorch:$(ROCM_TAG)`, `$(IMAGE_REGISTRY)/diffusers:$(DIFFUSERS_VERSION)-$(ROCM_TAG)[-video]` | `diffusers`, `diffusers/video`, `diffusers/run` | Selects `serve` or `video` extension stage, base `pytorch` image, and output tag. |
| `WITH_VLLM` | `1` | `vllm` | `0` skips vLLM and produces the de-vendored torch-only image, named `pytorch` instead of `vllm`. |
| `LUCEBOX_REPO` / `LUCEBOX_REF` | `Luce-Org/lucebox` / the commit in `engines/lucebox/lucebox.mk` | `lucebox` | Repository (`owner/repo` or any git URL) and commit SHA, tag or branch. A non-default repository adds its `<owner>-<repo>` slug before the ref (`lucebox:<slug>-<ref>-<arch>`), so a fork at `main` never overwrites the upstream tag. |
| `LUCEBOX_GPU_TARGETS` | `GPU_TARGETS` minus `gfx1150` and the CDNA targets (default result `gfx1100;gfx1151;gfx1201`) | `lucebox` | Targets for `luce_server`. An explicit value must be a subset of `GPU_TARGETS`, because lucebox builds on that base. `gfx1150` is excluded by the rocWMMA 2.0.0 header gap, CDNA by wave64. |
| `LUCEBOX_ENABLE_BSA` | `OFF` | `lucebox` | `ON` builds block-sparse attention backed by rocWMMA sparse flash-attention kernels (build arg `ENABLE_BSA`, tag suffix `-bsa`). |
| `FEDORA_VERSION` | `45` | `portable-tarball` | Fedora release tag for throwaway `fedora-minimal` containers used during portable tarball patching and verification. Base and `vllm` builds use digest-pinned `FEDORA_RUNTIME_BASE`. |
| `TRITON_CACHE` | `.cache/triton` under the repository | `vllm/run` (`vllm-run`) | Host directory mounted at `/root/.triton/cache` (no `:z`: the run already passes `--security-opt label=disable`). A make variable, not a container `ENV`. |
| `SBOM` | `0` | engine targets | `1` attaches CycloneDX and SPDX SBOMs to the built image. |
| `local.mk` | absent | All | Gitignored file read before `versions/`, for personal defaults. A `GPU_TARGETS` there also selects the SDK family and the torch line; a command-line or environment value still wins. |
| `PODMAN_BUILD_ARGS` | empty | Every build target (`rocm-build`, `rocm-runtime`, `llamacpp` both backends, `flm`, `vllm`, `lucebox`) | Appended to the `podman build` invocation, so anything podman accepts can be passed without editing the graph: `PODMAN_BUILD_ARGS='--network host --pull never'`. Splits on spaces. |
| `PODMAN_RUN_ARGS` | empty | `<engine>/run`, `shell` | Appended to the `podman run` invocation, before the image name, for example `--ipc host` or an extra `-v`. Splits on spaces. |
| `EXTRA_ARGS` | empty | `<engine>/run` | Appended to the server command line after the image name, for example `EXTRA_ARGS='--alias qwen --no-webui'`. Splits on spaces. |
| `PORT` | `8090` | `run`, `llamacpp/run`, `sdcpp/run`, `audiocpp/run`, `vllm/run`, `lucebox/run`, `flm/run`, `bench/npu` | Port the server binds on `127.0.0.1` (`--port` for llama-server, audiocpp_server, vLLM, luce_server and `flm serve`; `--listen-port` for `sd-server`). |
| `IMG` | per target | `run`/`llamacpp/run`, `shell`, `sbom` | Image to run, inspect or scan. `shell` defaults it to `BUILD_IMAGE` (the toolchain base); the run targets default it to the engine's tag. A command-line `IMG=` always wins. |

### 1.2 Build Arguments (`ARG`)

| Argument | Containerfile | Purpose |
|---|---|---|
| `FEDORA_RUNTIME_BASE`, `ROCM_VERSION`, `GPU_TARGETS`, `THEROCK_TARBALL` | `bases/rocm` | Digest-pinned `fedora-minimal:45` base image, SDK version, target scope for the per-arch kernel data kept in both bases, and the tarball file name (`therock-dist-linux-<FAMILY>-<ROCM_VERSION>.tar.gz`). |
| `ROCM_PATH` | All | SDK install prefix, `/opt/rocm`. |
| `BUILD_IMAGE`, `RUNTIME_IMAGE` | All engine files | Base images the build and serve stages start from: `rocm-build`/`rocm-runtime` for the ROCm engines, `FEDORA_BUILD_BASE`/`FEDORA_RUNTIME_BASE` (digest-pinned `fedora`/`fedora-minimal`) for the Vulkan and NPU images. `vllm` also uses `FEDORA_RUNTIME_BASE` for its `wheel-none` and `venv-build` stages. |
| `MESA_VERSION`, `MESA_KOJI`, `MESA_SIGNING_KEY` | `llamacpp-vulkan`, `sdcpp-vulkan`, `audiocpp-vulkan`, `loom-vulkan` | The Mesa build, the Koji package root and the signing key id the `mesa` stage downloads from (`<MESA_KOJI>/<ver>/<rel>/data/signed/<key>/x86_64/`). Required; the build fails without them. |
| `LOOM_VERSION`, `LOOM_WHL_URL`, `LOOM_WHL_SHA256` | `loom-rocm`, `loom-vulkan` | Pinned `hrx-loom` wheel version, PyPI URL, and lower-case 64-hex SHA256 digest checked in the `wheel` stage. Required. |
| `COPR_URL`, `COPR_KEY_URL`, `COPR_KEY_FPR` | `flm` | The Copr project's package root, the URL of its signing key, and the key's full upper-case fingerprint. The fetched key must match the fingerprint or the build fails. Required. |
| `FLM_VERSION`, `HRX_VERSION`, `XRT_VERSION` | `flm` | The pinned RPM builds (`<ver>-<rel>.fc<N>`, same Fedora release as the base). `FLM_VERSION` applies to both targets; `HRX_VERSION` is passed to `copr` / `serve` and `XRT_VERSION` is passed to `copr-xrt` / `serve-xrt`. Required. |
| `LLAMACPP_COMMIT` | `llamacpp`, `llamacpp-vulkan` | The full commit `CACHEBUST` resolved to (annotated tags peeled), or `unresolved` (default fallback on ROCm; requires `ALLOW_UNRESOLVED=1` on Vulkan). The build fails if the checked-out commit differs; it becomes the `org.opencontainers.image.revision` label. |
| `SDCPP_COMMIT` | `sdcpp`, `sdcpp-vulkan` | The full commit `CACHEBUST` resolved to (annotated tags peeled), or `unresolved` (default fallback on ROCm; requires `ALLOW_UNRESOLVED=1` on Vulkan). Fails if checked-out `HEAD` differs; becomes the `org.opencontainers.image.revision` label. |
| `SDCPP_REPO`, `SDCPP_REF`, `SD_EXTRA_CMAKE_ARGS` | `sdcpp`, `sdcpp-vulkan` | `stable-diffusion.cpp` repository, ref, and extra CMake flags. |
| `AUDIOCPP_COMMIT` | `audiocpp`, `audiocpp-vulkan` | The full commit `CACHEBUST` resolved to (annotated tags peeled), or `unresolved` (default fallback on ROCm; requires `ALLOW_UNRESOLVED=1` on Vulkan). Fails if checked-out `HEAD` differs; becomes the `org.opencontainers.image.revision` label. |
| `AUDIOCPP_REPO`, `AUDIOCPP_REF`, `AUDIOCPP_MODEL_SET`, `AUDIOCPP_MODELS`, `AUDIOCPP_EXTRA_CMAKE_ARGS` | `audiocpp`, `audiocpp-vulkan` | `audio.cpp` repository, ref, model composite selection, and extra CMake flags. |
| `GPU_TARGETS` | `llamacpp`, `vllm`, `lucebox` | Compile and kernel-data scope. `llamacpp` and `lucebox` build stages re-assert `ENV GPU_TARGETS`; `vllm` uses the `ARG` only. No base stage bakes it as `ENV`. |
| `LLAMACPP_REPO`, `LLAMACPP_REF` | `llamacpp`, `llamacpp-vulkan` | Source repository and ref. |
| `LLAMA_BUILD_EXAMPLES` | `llamacpp` | Make variable, default `OFF`. `ON` builds and ships every llama.cpp tool and example (several GB: each binary is statically linked with the full GPU device code). |
| `LLAMA_EXTRA_TARGETS` | `llamacpp` | Extra CMake targets; the Makefile sets it to `LLAMA_BENCH_TARGETS` when `VARIANT=bench`. |
| `LLAMA_BENCH_TARGETS` | `llamacpp` | Make variable, default `llama-bench llama-batched-bench`. Overridable because older refs and forks keep `llama-batched-bench` under `examples/`. |
| `LLAMA_EXTRA_CMAKE_ARGS` | `llamacpp` | Extra CMake options (for example from a recipe). |
| `CACHEBUST` | `llamacpp`, `llamacpp-vulkan`, `lucebox`, `vllm` source builds | The Makefile sets it to the ref's current commit (`git ls-remote` on the host, run with `GIT_TERMINAL_PROMPT=0` and a 20 s timeout), so the source-fetch layer reruns only when the ref moved. A bare SHA is used as-is. |
| `LUCEBOX_REPO`, `LUCEBOX_REF`, `ENABLE_BSA`, `PATCH_SCRIPT` | `lucebox` | Lucebox source and BSA switch. `PATCH_SCRIPT` is the patch script as a path inside the engine's build context: `patches/lucebox.patch.sh`, which is `engines/lucebox/patches/lucebox.patch.sh` on disk. |
| `PYVER` | `vllm` | CPython version of the Fedora `python${PYVER}` package and the venv: `3.14` on the go-forward line, `3.13` on stable. |
| `TORCH_INDEX`, `TORCH_VERSION`, `TORCHVISION_VERSION`, `TORCHAUDIO_VERSION` | `vllm` | Wheel index and exact versions of the torch stack. Go-forward: `GO_FORWARD_INDEX`. Stable: per-family index (`https://repo.amd.com/rocm/whl/<FAMILY>/`). `engines/vllm/torch-stack.sh` resolves triton and the device wheels from torch's metadata. |
| `TORCH_DEVICE_EXTRAS` | `vllm` | Go-forward line only: `device-<arch>,...` for every GPU target, generated from `GPU_TARGETS`. Each extra pulls the per-arch device wheel and its family wheel (`amd-torch-device-gfx110x`, `gfx115x`, `gfx12-0`); installed last. Empty on the stable line. |
| `FLASH_ATTN_WHL` | `vllm` | AMD's `flash_attn-2.8.3-py3-none-any.whl` (Triton AMD build, pure Python), installed with `--no-deps`. One pin for both lines. |
| `AITER_WHL` | `vllm` | `--no-deps` aiter wheel of the go-forward line (`GO_FORWARD_AITER_WHL`); empty on the stable line. |
| `WITH_VLLM` | `vllm` | See `WITH_VLLM` above. |
| `VLLM_SRC_REPO`, `VLLM_SRC_REF`, `VLLM_WHEEL_STAGE` | `vllm` | Source-build inputs; `VLLM_WHEEL_STAGE` is `wheel-src` for source builds and `wheel-none` otherwise. |
| `VENV` | `vllm` | Venv location (`/opt/vllm-venv` for `vllm`, `/opt/pytorch-venv` for `pytorch`). |

---

## 2. Runtime Environment Variables (`ENV`)

### 2.0 Variables Baked Into Images

| Image | Baked `ENV` |
|---|---|
| `rocm-runtime` | `ROCM_PATH=/opt/rocm`, `HIP_PATH=/opt/rocm`, `LD_LIBRARY_PATH=/opt/rocm/lib`, `PATH` |
| `llamacpp` (serve, bench) | Inherits the `rocm-runtime` values. Entrypoint `llama-server`, port 8080. |
| `llamacpp` Vulkan (serve, bench) | `VK_DRIVER_FILES=/usr/share/vulkan/icd.d/radeon_icd.x86_64.json` (RADV only, so lavapipe, Mesa's CPU Vulkan driver, is never picked up silently). Entrypoint `llama-server`, port 8080. |
| `sdcpp` (`BACKEND=rocm`) | Inherits the `rocm-runtime` values. Entrypoint `/usr/local/bin/sd-server`, port 8080. |
| `sdcpp` Vulkan | `VK_DRIVER_FILES=/usr/share/vulkan/icd.d/radeon_icd.x86_64.json` (RADV only). Entrypoint `/usr/local/bin/sd-server`, port 8080. |
| `audiocpp` (`BACKEND=rocm`) | Inherits the `rocm-runtime` values; registers `/usr/local/lib64` via `ldconfig`. Entrypoint `/usr/local/bin/audiocpp_server`, port 8080. |
| `audiocpp` Vulkan | `VK_DRIVER_FILES=/usr/share/vulkan/icd.d/radeon_icd.x86_64.json` (RADV only); registers `/usr/local/lib64` via `ldconfig`. Entrypoint `/usr/local/bin/audiocpp_server`, port 8080. |
| `flm` | `FLM_MODEL_PATH=/flm` (models are read from `/flm/models/<dir>`), `FLM_DISABLE_UPDATE_CHECK=1`. Entrypoint `/usr/bin/flm`, port 52625. Run with `--device /dev/accel/accel0 --ulimit memlock=-1:-1`. |
| `loom` (`BACKEND=rocm`, serve) | Minimal native runtime on `fedora-minimal:45`, no ROCm SDK and no Python. Entrypoint `/usr/local/bin/loom-serve`, port 8080. `import` adds `PATH="/opt/loom-venv/bin:${PATH}"` and sets entrypoint `/opt/loom-venv/bin/loom-fetch`. |
| `loom` (`BACKEND=vulkan`, serve) | `VK_DRIVER_FILES=/usr/share/vulkan/icd.d/radeon_icd.x86_64.json` (RADV only, so lavapipe never runs silently on CPU). Entrypoint `/usr/local/bin/loom-serve`, port 8080. `import` adds `PATH="/opt/loom-venv/bin:${PATH}"` and sets entrypoint `/opt/loom-venv/bin/loom-fetch`. |
| `pytorch` | `VIRTUAL_ENV`, `PATH`, `ROCM_PATH`, `HIP_PATH`, `LD_LIBRARY_PATH` (SDK lib, `llvm/lib`, `rocm_sysdeps/lib`, `host-math/lib`), `TORCH_BLAS_PREFER_HIPBLASLT=1`, `PYTORCH_HIP_ALLOC_CONF=expandable_segments:True`. Entrypoint runs `python` (or the given command). |
| `vllm` | Inherits `pytorch` values plus `VLLM_ROCM_USE_AITER=0`, `FLASH_ATTENTION_TRITON_AMD_ENABLE=TRUE`, `VLLM_ROCM_USE_SKINNY_GEMM=0`. Entrypoint `vllm serve`, port 8000. |
| `vllm-omni` | Inherits `vllm` values, reinforces `VLLM_ROCM_USE_AITER=0` and `VLLM_ROCM_USE_SKINNY_GEMM=0`, overrides `FLASH_ATTENTION_TRITON_AMD_ENABLE=FALSE` (avoids `flash-attn` 2.8.3 / Triton 3.9.0 import crash), and sets `MIOPEN_DEBUG_CONV_IMPLICIT_GEMM_ASM_FWD_GTC_XDLOPS_NHWC=0`, `HF_HUB_DISABLE_TELEMETRY=1`, `DO_NOT_TRACK=1`. Entrypoint `vllm-omni serve --omni`, port 8000. |
| `diffusers` (`serve`, `video`) | Inherits `pytorch` values plus `DO_NOT_TRACK=1`, `HF_HUB_DISABLE_TELEMETRY=1`. Entrypoint `/usr/local/bin/rh-diffusers-serve`, port 8080. |
| `lucebox` | Inherits the `rocm-runtime` values. |

The `llamacpp` serve image (both backends) ships `llama-server`, `llama-cli`, `llama-quantize`, and `llama-perplexity`. The bench image adds `llama-bench` and `llama-batched-bench`; `LLAMA_BUILD_EXAMPLES=ON` adds every other tool and example.

The variables in the tables below are run-time options passed with `-e`; none of them are baked into an image except where a row says so.

### 2.1 ROCm & HSA Subsystem Variables

| Variable | Recommended / Default | Scope | Description & Rationale |
|---|---|---|---|
| `HSA_ENABLE_SDMA` | unset (`1`); `0` as a tuning knob on APUs | System / ROCr | Controls System Direct Memory Access engines. Not baked into any image. On integrated APUs (`gfx1150`, `gfx1151`), set to `0` if device initialization timeouts or freezes occur during weight copies; it forces compute-shader blit kernels instead of hardware DMA queues. Leave unset on discrete cards (`gfx1201`, `gfx1100`) for direct PCIe transfer bandwidth. |
| `GPU_MAX_HW_QUEUES` | `8` | HSA Driver | Sets maximum concurrent hardware execution queues in the AMD HSA driver. Increasing from default 4 to 8 allows concurrent inference streams to interleave kernel dispatch efficiently. |
| `GPU_MAX_ALLOC_PERCENT` | `100` | ROCm Driver | Configures maximum percentage of system or device memory the ROCm runtime can allocate. Prevents artificial 85% clamp on unified memory systems. |
| `HIP_VISIBLE_DEVICES` | `0` (or target device index) | HIP Runtime | Restricts visible GPU indices to HIP applications. Essential for pinning inference processes to specific cards. Verify target index with `rocm-smi`. |
| `ROCR_VISIBLE_DEVICES` | Device UUID or index | ROCr / HSA | Controls device visibility at the lowest HSA runtime layer. Takes precedence over `HIP_VISIBLE_DEVICES` when resolving HSA topology. |

### 2.1a Vulkan (Mesa RADV) Variables

| Variable | Recommended / Default | Scope | Description & Rationale |
|---|---|---|---|
| `GGML_VK_VISIBLE_DEVICES` | `0` (or target device index) | ggml-vulkan | Comma-separated Vulkan device indices llama.cpp uses; the Vulkan counterpart of `HIP_VISIBLE_DEVICES`. Indices follow the Vulkan device order, which `llama-server` prints at start-up. `make run BACKEND=vulkan` sets it from `DEVICE`. |
| `VK_DRIVER_FILES` | RADV manifest (baked) | Vulkan loader | Restricts the loader to the listed ICD manifests. Baked into the Vulkan image; overriding it can re-enable lavapipe. |
| `MESA_SHADER_CACHE_DIR` | `/var/cache/mesa` under `make run BACKEND=vulkan` | Mesa | Where Mesa caches compiled pipelines. A persistent host mount avoids recompiling shaders at every container start. |

Tuning knobs for the Vulkan backend (micro-batch, `GGML_VK_*`, `RADV_*`) are in the [Runtime Performance Tuning Guide](../guides/runtime-tuning.md).

### 2.2 PyTorch ROCm Variables

| Variable | Recommended / Default | Scope | Description & Rationale |
|---|---|---|---|
| `TORCH_BLAS_PREFER_HIPBLASLT` | `1` | PyTorch BLAS | Forces PyTorch to dispatch matrix multiplications via hipBLASLt instead of legacy rocBLAS, yielding higher GEMM throughput on RDNA3/4 architectures. Baked into `engines/vllm/Containerfile.rocm` only. |
| `PYTORCH_HIP_ALLOC_CONF` | `expandable_segments:True` | PyTorch Allocator | Enables virtual memory segment expansion in the HIP caching allocator. Prevents out-of-memory errors caused by memory address space fragmentation during dynamic sequence batching. Baked into `engines/vllm/Containerfile.rocm`; pass with `-e` for other images. |
| `PYTORCH_TUNABLEOP_ENABLED` | `0` (Default) <br> `1` (Tuning) | PyTorch TunableOp | Enables the AMD ROCm TunableOp autotuning framework (`torch.cuda.tunable`). When enabled, benchmarks candidate GEMM kernels (hipBLASLt, Tensile, rocBLAS) for active matrix dimensions. |
| `PYTORCH_TUNABLEOP_TUNING` | `0` (Serving) <br> `1` (Profiling) | PyTorch TunableOp | Controls tuning mode. Set to `1` during profiling runs to evaluate and select the fastest kernel. Set to `0` during serving to lock in selected kernels without runtime benchmarking overhead. |
| `PYTORCH_TUNABLEOP_FILENAME` | `/path/to/tunableop.csv` | PyTorch TunableOp | Path to the CSV file storing recorded TunableOp kernel selections across runs. |

### 2.3 vLLM Execution Variables

| Variable | Recommended / Default | Scope | Description & Rationale |
|---|---|---|---|
| `VLLM_ROCM_USE_AITER` | `0` | vLLM Backend | Disables AMD AITER kernels. **Strict requirement on RDNA4 (`gfx1201`):** AITER kernels contain CDNA-specific machine code that causes illegal instruction crashes on RDNA. Baked into the `vllm` stage of `engines/vllm/Containerfile.rocm`. |
| `FLASH_ATTENTION_TRITON_AMD_ENABLE` | `TRUE` | vLLM Attention | Routes flash-attention operations through the Triton AMD compiler backend rather than Composable Kernel (CK). Required for RDNA3 and RDNA4 support. Baked into the `vllm` stage of `engines/vllm/Containerfile.rocm`. |
| `VLLM_ROCM_USE_SKINNY_GEMM` | `0` | vLLM Kernels | Disables skinny GEMM kernel overrides that trigger stability and numerical faults on RDNA hardware. Baked into the `vllm` stage of `engines/vllm/Containerfile.rocm`. |
| `MIOPEN_DEBUG_CONV_IMPLICIT_GEMM_ASM_FWD_GTC_XDLOPS_NHWC` | `0` | vLLM-Omni Convolutions | Disables the nondeterministic MIOpen implicit-GEMM bf16 conv solver so identical seeds produce consistent outputs. Baked into `engines/vllm-omni/Containerfile.rocm`. |
| Triton kernel cache | mount at `/root/.triton/cache` | Triton JIT | Directory where dynamically compiled Triton kernels are cached. Mounting a persistent host volume there reduces cold startup latency from ~30 seconds to ~9 seconds. `make vllm/run` (alias `vllm-run`) mounts the host directory named by the `TRITON_CACHE` make variable. |

### 2.4 llama.cpp Execution Variables

| Variable | Recommended / Default | Scope | Description & Rationale |
|---|---|---|---|
| `LLAMA_ARG_FLASH_ATTN` | `on` | `llama-server` | Toggles Flash Attention in ggml. Tiling attention across scratchpad memory cuts intermediate VRAM consumption by 30% to 50% and accelerates prefill on context windows larger than 2,048 tokens. Equivalent to `-fa` CLI flag. |
| `LLAMA_ARG_CACHE_TYPE_K` | `f16` (Default) <br> `q8_0` (APU) | `llama-server` | Quantization type for Key cache tensors. Setting to `q8_0` or `q4_0` reduces memory footprint and cuts memory bus traffic on bandwidth-constrained APU architectures. Equivalent to `-ctk` CLI flag. |
| `LLAMA_ARG_CACHE_TYPE_V` | `f16` (Default) <br> `q8_0` (APU) | `llama-server` | Quantization type for Value cache tensors. Setting to `q8_0` or `q4_0` matches Key cache quantization. Equivalent to `-ctv` CLI flag. |
| `LLAMA_ARG_THREADS` | `4` to `8` | `llama-server` | Number of CPU compute threads allocated for single-token generation decoding. Kept small to eliminate CPU thread synchronization barriers. Equivalent to `-t` CLI flag. |
| `LLAMA_ARG_THREADS_BATCH` | Physical CPU core count | `llama-server` | Number of CPU compute threads allocated for batch prompt ingestion and prefill processing. Equivalent to `-tb` CLI flag. |
