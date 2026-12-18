# stable-diffusion.cpp (`engines/sdcpp/`)

[stable-diffusion.cpp](https://github.com/leejet/stable-diffusion.cpp)
(`sd-server`, `sd-cli`), compiled AOT for AMD GPUs on ROCm (HIP/hipBLASLt)
or Vulkan (Mesa RADV).

## Build

```bash
# ROCm (defaults to GPU_TARGETS from versions/amd.mk)
make sdcpp SDCPP_REF=master
make sdcpp GPU_TARGETS=gfx1201 SDCPP_REF=786ac39b36526c7d1b880b4f5bb316d278dc7b75

# Vulkan (Mesa RADV, no ROCm)
make sdcpp BACKEND=vulkan SDCPP_REF=<commit-or-tag>
make sdcpp/vulkan SDCPP_REF=<commit-or-tag>
```

## Run

```bash
# Serve a GGUF diffusion checkpoint on ROCm device 0
make sdcpp/run MODELS=/path/to/models MODEL=model.gguf DEVICE=0 PORT=8090

# Serve on Vulkan (Mesa RADV)
make sdcpp/run BACKEND=vulkan MODELS=/path/to/models MODEL=model.gguf DEVICE=0 PORT=8090
```

`sd-server` speaks the OpenAI image API (`GET /v1/models`,
`POST /v1/images/generations`, `POST /v1/images/edits`) and listens on a Unix
domain socket when `--listen-ip` ends in `.sock`. Both ROCm and Vulkan builds
enable WebP and WebM (`-DSD_WEBP=ON -DSD_WEBM=ON`) for `/sdcpp/v1/vid_gen`
WebM video output.

## Tested

| Model | Device | Result |
|---|---|---|
| `AtomicChat/Qwen-Image-2.1-Turbo-GGUF` (`Q8_0` DiT) + `AtomicChat/Qwen-Image-2.1-Turbo-Uncensored-GGUF` (`Q8_0` encoder, `BF16` mmproj) + `Comfy-Org/Qwen-Image-2.1` (`BF16` VAE) | Radeon AI PRO R9700 (gfx1201) | `sd-server` over Unix domain socket (`--attn-type off,diffusion=flash`, 8 Euler steps); `512x512` `POST /v1/images/generations` in 3.60s; `512x320` aspect-preserving `POST /v1/images/edits` (without `size`) in 4.64s |
