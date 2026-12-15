# vLLM Patches

Optional source patches applied on top of `GO_FORWARD_VLLM_REF` when named by `GO_FORWARD_VLLM_PATCH` in `versions/amd.mk`.

This directory is copied into the `wheel-src` stage by `engines/vllm/Containerfile.rocm` (`COPY patches /patches`), so it remains tracked even when no active patch is carried.
