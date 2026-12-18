# engines/vllm-omni

[vLLM-Omni](https://github.com/vllm-project/vllm-omni), layered on backshop's
de-vendored ROCm `vllm` image (`make vllm`) for multimodal image, audio, and
video serving (`/v1/videos*`) with CDNA-specific AITER kernels disabled for RDNA
targets (`VLLM_ROCM_USE_AITER=0`).

## Build

```bash
make vllm                 # base: localhost/vllm:<rocm-tag>
make vllm-omni            # -> localhost/vllm-omni:<vllm-omni-ver>-<rocm-tag>
```

## Run

```bash
make vllm-omni/run MODEL=/models/wan2.2-ti2v-5b DEVICE=0 PORT=8091
```

The entrypoint is `vllm-omni serve --omni`. Passing `serve` without `--omni`
delegates back to plain `vllm` without Omni endpoints.

## Runtime defaults

- `VLLM_ROCM_USE_AITER=0`: disables AITER kernels on RDNA targets (`gfx1100`,
  `gfx1151`, `gfx1201`).
- `FLASH_ATTENTION_TRITON_AMD_ENABLE=FALSE`: avoids the `flash-attn` 2.8.3
  `bwd_prefill_onekernel` import crash under Triton 3.9.0's stricter
  `@triton.autotune` key check; `vllm-omni` falls back cleanly with
  `get_flash_attn_version() == None`.
- `VLLM_ROCM_USE_SKINNY_GEMM=0`: avoids skinny-GEMM regressions inherited from
  `vllm`.
- `MIOPEN_DEBUG_CONV_IMPLICIT_GEMM_ASM_FWD_GTC_XDLOPS_NHWC=0`: avoids
  nondeterministic bf16 convolution outputs for identical seeds.
