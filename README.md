# backshop

Container images and reproducible build recipes for local LLM inference, with AMD ROCm and Vulkan as first-class targets.

Operational contract and build invariants live in [`AGENTS.md`](AGENTS.md). Architecture, ADRs, operator guides, and tag specifications live in [`docs/`](docs/).

## Engines and bases

| Image | Stack | Build target | Variants |
|---|---|---|---|
| `rocm-build` / `rocm-runtime` | AMD ROCm SDK bases (`gfx1100;gfx1150;gfx1151;gfx1201`) | `make bases` | `ENABLE_CDNA=1`, `ROCM_VERSION=...` |
| `llamacpp` | AMD ROCm (HIP) or Vulkan (Mesa RADV) | `make llamacpp` | `BACKEND=rocm\|vulkan`, `VARIANT=serve\|bench\|video` |
| `sdcpp` | `stable-diffusion.cpp` on ROCm (HIP) or Vulkan (Mesa RADV) | `make sdcpp` | `BACKEND=rocm\|vulkan`, `SDCPP_REF=...` |
| `audiocpp` | `audio.cpp` on ROCm (HIP) or Vulkan (Mesa RADV) | `make audiocpp` | `BACKEND=rocm\|vulkan`, `AUDIOCPP_REF=...` |
| `pytorch` | De-vendored ROCm PyTorch base | `make pytorch` | Go-forward (`3.14`) or stable (`3.13`) |
| `vllm` | vLLM on `pytorch` / ROCm | `make vllm` | `VARIANT=serve\|video` (`make vllm/video`), `VLLM_SOURCE=auto\|prebuilt\|source` |
| `vllm-omni` | vLLM-Omni multimodal server on `vllm` (`VLLM_ROCM_USE_AITER=0`) | `make vllm-omni` | `VLLM_OMNI_VERSION=...` |
| `infinity` | Infinity embeddings on `pytorch` | `make infinity` | `INFINITY_VERSION=...` |
| `diffusers` | Diffusers server (`rh-diffusers-serve`) on `pytorch` | `make diffusers` | `VARIANT=serve\|video` (`make diffusers/video`) |
| `lucebox` | Lucebox (`luce_server`) on ROCm | `make lucebox` | `LUCEBOX_GPU_TARGETS=...` |
| `loom` | HRX Loom (`libamdf` or Mesa RADV) | `make loom` | `BACKEND=rocm\|vulkan`, `VARIANT=serve\|import` |
| `flm` | FastFlowLM on AMD XDNA2 NPU | `make flm` | `FLM_RUNTIME=hrx\|xrt` (`make flm/xrt`) |

Remaining media engines (`whisper`, `kokoro`) live in a separate downstream project built on these base images.

## Quick start

### Pull published images

Pre-built images are published to `ghcr.io/roundhouse-is` under the tag grammar in [`docs/reference/matrix-and-tags.md`](docs/reference/matrix-and-tags.md):

```sh
podman pull ghcr.io/roundhouse-is/rocm-runtime:10.2.0-gfx1100-gfx1150-gfx1151-gfx1201
podman pull ghcr.io/roundhouse-is/llamacpp:rocm10.2.0-gfx1100-gfx1150-gfx1151-gfx1201-master
podman pull ghcr.io/roundhouse-is/llamacpp:vulkan-mesa26.3.2-2.fc45-master
podman pull ghcr.io/roundhouse-is/flm:1.0.15-1.fc45-hrx0.3.0-8.fc45
```

### Build locally

`make help` lists every target, `make print-<VAR>` prints a resolved variable, and `make -n <target>` prints the full `podman` command.

```sh
# 1. Shared ROCm SDK bases (no GPU needed; scope GPU_TARGETS for smaller single-arch builds)
make rocm/fetch bases
make rocm/fetch bases GPU_TARGETS=gfx1201

# 2. ROCm engines
make llamacpp REF=master
make sdcpp SDCPP_REF=master
make audiocpp AUDIOCPP_REF=main
make pytorch && make infinity && make diffusers && make diffusers/video
make vllm && make vllm-omni
make lucebox

# 3. Non-ROCm engines (no rocm/fetch or bases needed)
make llamacpp BACKEND=vulkan REF=b11515
make sdcpp BACKEND=vulkan SDCPP_REF=master
make audiocpp BACKEND=vulkan AUDIOCPP_REF=main
make flm
make loom

# 4. Community fork recipes
make recipes
make recipe/rocmfpx
```

### Run on the target host

Verify the target GPU is idle (`rocm-smi`) before starting a container.

```sh
# llama.cpp (ROCm or Vulkan)
make run IMG=localhost/llamacpp:rocm10.2.0-gfx1201-master MODELS=/models MODEL=model.gguf DEVICE=0
make run BACKEND=vulkan REF=b11515 MODELS=/models MODEL=model.gguf DEVICE=0

# FastFlowLM (XDNA2 NPU; requires /dev/accel/accel0 and memlock=-1:-1)
make run BACKEND=npu FLM_TAG=llama3.2:1b NPU_MODELS=/path/to/flm/models

# vLLM, HRX Loom, and Lucebox
make vllm/run MODEL=/models/hf-repo VLLM_IMG=localhost/vllm:...
make loom/run MODELS=/models MODEL=inkling2 DEVICE=0 PORT=8090
make lucebox/run MODEL=model.gguf DRAFT=draft.gguf DEVICE=0 PORT=8090

# A/B benchmark ROCm vs Vulkan at one ref
make bench/ab REF=b11515 GPU_TARGETS=gfx1151 MODELS=/models MODEL=model.gguf
```

Personal defaults (`GPU_TARGETS`, `ROCM_VERSION`, `ENABLE_CDNA`, `MODELS`, `NPU_MODELS`, `IMAGE_REGISTRY`, `EXTRA_ARGS`) go in a gitignored `local.mk`.

## External recipes and GitHub Action

External repositories can build custom fork images against `backshop` bases with [`action.yml`](action.yml) (`roundhouse-is/backshop@main`):

```yaml
- uses: roundhouse-is/backshop@main
  with:
    recipe: recipes/my-fork.mk
    image-registry: ghcr.io/${{ github.repository_owner }}
    push: true
```

The full recipe contract is in [`docs/guides/recipe-specification.md`](docs/guides/recipe-specification.md).

## Portable bundles and SBOMs

For hosts without Podman, `make portable/tarball REF=master` extracts the ROCm `llamacpp` binaries and their full ROCm runtime closure into `dist/*.tar.gz`, then verifies `ldd` resolution inside throwaway containers.

Passing `SBOM=1` to any engine build (or running `make sbom IMG=<image>`) embeds CycloneDX and SPDX manifests at `/usr/share/sbom/` via containerized `syft` and writes sidecars under `sbom/`.

## Repository layout

```text
bases/rocm/Containerfile              shared ROCm SDK base -> rocm-build / rocm-runtime
engines/<engine>/                     Containerfiles and <engine>.mk build graph
mk/                                   shared build graph (common, bases, recipes, bench, runtime, site, utilities)
versions/                             pinned Fedora/Mesa (common.mk) and AMD pins (amd.mk)
recipes/                              community fork recipes
scripts/                              benchmark, candidate, CI, and portable-bundle helpers
site/                                 landing page and docs theme (`make site`)
docs/                                 OKF v0.2 documentation bundle
```
