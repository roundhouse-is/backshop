# engines/infinity

[Infinity](https://github.com/michaelfeil/infinity) (`infinity_emb`), an
OpenAI-compatible embedding server, on the torch-only ROCm image. Design notes
and the patch table are in `AGENTS.md` §9.

## Build

```bash
make pytorch              # base: localhost/pytorch:<rocm-tag> (alias: make vllm WITH_VLLM=0)
make infinity             # → localhost/infinity:0.0.80-<rocm-tag>
```

## Run

```bash
podman run --rm --device /dev/kfd --device /dev/dri --group-add keep-groups \
  --security-opt label=disable -p 127.0.0.1:7997:7997 \
  -v /path/to/model:/models/m:ro localhost/infinity:0.0.80-<rocm-tag> \
  --model-id /models/m --served-model-name m --trust-remote-code \
  --device cuda --engine torch --dtype bfloat16 --port 7997
```

`POST /embeddings` takes text, or images as URLs or data URIs with
`"modality": "image"`.

## Tested

| Model | Device | Result |
|---|---|---|
| `mistralai/Mistral-Multimodal-Embed-1B` | Radeon AI PRO R9700 (gfx1201), bf16 | text cosine ≥ 0.9999 and image cosine ≥ 0.9997 against the model card's CPU fp32 code; 31 images/s at 8 concurrent requests of 8; 3.3 GiB peak VRAM |

Give the server its own VRAM: on a card with about 4.6 GiB free beside other
processes it returned wrong image embeddings and NaN without an error.
