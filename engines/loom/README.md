# HRX Loom (`hrx-loom`)

Container images for [HRX Loom](https://github.com/ROCm/hrx-system): the Loom
compiler, runtime, serving server (`loom-serve`), hardware inventory tool
(`amdf-info`), and model acquisition CLI (`loom-fetch`).

## Backends and Variants

- **`Containerfile.rocm` (`BACKEND=rocm`, default):** runs on AMD GPUs via the
  `libamdf` runtime bundled inside `libiree.so`, talking directly to `/dev/kfd`
  and `/dev/dri`. No ROCm SDK installation is required, and no `GPU_TARGETS`
  build arg is needed because Loom JIT-compiles `.loom` programs for the active
  device at load time.
- **`Containerfile.vulkan` (`BACKEND=vulkan`):** installs the Koji-pinned,
  signature-verified Mesa RADV build (`MESA_VERSION`) and `vulkan-loader`
  alongside Loom. `VK_DRIVER_FILES` is pinned to RADV so lavapipe never runs
  silently on CPU.
- **`VARIANT=serve` (default):** minimal native-only runtime (`loom-serve`,
  `amdf-info`, `loom-run`, `loom-compile`, `libiree.so`, `libloomc.so`) with no
  Python dependency.
- **`VARIANT=import` (`make loom/import`):** layers Python and `hrx-loom[hf]`
  (`loom-fetch` + `huggingface_hub`) onto `serve` for fetching portable Loom
  model packages without bloating the serving image.

All pins (`LOOM_VERSION`, `LOOM_WHL_URL`, `LOOM_WHL_SHA256`) live in
`versions/amd.mk`; the digest-pinned Fedora bases and Mesa pins live in
`versions/common.mk`. The `wheel` stage checks the downloaded wheel against
`LOOM_WHL_SHA256` and asserts its `METADATA` version before unpacking.

## Build and Run

```sh
# AMD GPU (libamdf, no ROCm SDK)
make loom                                # localhost/loom:rocm-0.3.0
make loom/import                         # localhost/loom:rocm-0.3.0-import

# Vulkan 1.3 (Koji-pinned Mesa RADV)
make loom BACKEND=vulkan                 # localhost/loom:vulkan-mesa26.2.7-1.fc44-0.3.0
make loom/import BACKEND=vulkan          # localhost/loom:vulkan-mesa26.2.7-1.fc44-0.3.0-import

# Inspect host AMD GPUs read-only (does not activate devices)
podman run --rm --device /dev/kfd --device /dev/dri \
  --group-add video --group-add render --security-opt label=disable \
  --entrypoint /usr/local/bin/amdf-info localhost/loom:rocm-0.3.0

# Fetch a model package with the import image
podman run --rm -v /path/to/models:/models \
  localhost/loom:rocm-0.3.0-import \
  huggingface:loom-fun/unsloth-Inkling-2-Mini-loom:chat \
  --materialize=copy --output=/models/inkling2

# Serve a fetched model directory
make loom/run MODELS=/path/to/models MODEL=inkling2 DEVICE=0 PORT=8090
```

## Notes on Model Compatibility and Speculative Decoding

- Device selection uses `--device=URI` (`amdgpu://0`, `rdna://0`, `vulkan://0`,
  or `task`); `amdf-info` prints exact device identities and ignores
  `HIP_VISIBLE_DEVICES`/`ROCR_VISIBLE_DEVICES`.
- While Loom itself supports `vulkan://` for SPIR-V-compatible programs, a
  model package whose `.loom` kernels declare only `amdgpu.target<gfx11-generic>`
  and `amdgpu.target<gfx12-generic>` (such as
  `loom-fun/unsloth-Inkling-2-Mini-loom`) requires `BACKEND=rocm` (`amdgpu://`).
- Speculative decoding (DFlash) is configured via `execution.draft_depth` in
  the model card preset or a serving deployment JSON (`draft_depth: 0` disables
  drafting); there is no CLI `--draft_depth` flag on `loom-serve`.
