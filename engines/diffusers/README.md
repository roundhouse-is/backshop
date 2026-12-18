# engines/diffusers

[`rh-diffusers-serve`](bin/rh-diffusers-serve), an OpenAI-compatible UDS/HTTP
server for Hugging Face Diffusers pipelines (image generation/editing, audio
generation, and video generation/editing) layered on the torch-only ROCm image
(`make pytorch`).

## Variants

- `serve` (default): base image and audio runtime (`accelerate`, `transformers`,
  `fastapi`, `uvicorn`, `python-multipart`, SHA256-pinned `diffusers`).
- `video` (`make diffusers/video`, tag suffix `-video`): extends `serve` as a
  multi-stage layer adding H.264 MP4 codecs (`imageio`, `imageio-ffmpeg`, `av`)
  and video pipeline helpers (`einops`, `ftfy`, `scipy`, `soundfile`).

## Build

```bash
make pytorch              # base: localhost/pytorch:<rocm-tag>
make diffusers            # -> localhost/diffusers:<diffusers-ver>-<rocm-tag>
make diffusers/video      # -> localhost/diffusers:<diffusers-ver>-<rocm-tag>-video
```

## Run

```bash
make diffusers/run MODELS=/models MODEL=qwen-image-2.1-turbo DEVICE=0 PORT=8090
make diffusers/run VARIANT=video MODELS=/models MODEL=wan2.2-ti2v-5b DEVICE=0 PORT=8090
```

## Unit tests

```bash
make diffusers/test
```
