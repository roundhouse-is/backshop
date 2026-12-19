# engines/vllm-omni/vllm-omni.mk: vLLM-Omni multimodal server layered on the
# de-vendored ROCm vLLM image (`make vllm`), with AITER disabled for RDNA.
#
# Build context: this directory, so `podman build --file
# engines/vllm-omni/Containerfile.rocm engines/vllm-omni` works without Make
# given the build args below.

# --- vLLM-Omni configuration -------------------------------------------------
VLLM_OMNI_BASE_IMG ?= $(IMAGE_REGISTRY)/vllm:$(ROCM_TAG)
VLLM_OMNI_IMG      ?= $(IMAGE_REGISTRY)/vllm-omni:$(VLLM_OMNI_VERSION)-$(ROCM_TAG)

CLEAN_REPOS += vllm-omni

.PHONY: vllm-omni vllm-omni/run vllm-omni-run

##@ vLLM-Omni

vllm-omni: ## Build vLLM-Omni on the backshop vLLM ROCm image: [VLLM_OMNI_VERSION=... VLLM_OMNI_BASE_IMG=... SBOM=1]
	@$(PODMAN) image exists '$(VLLM_OMNI_BASE_IMG)' \
	  || { printf '%s missing: build it with `make vllm`\n' '$(VLLM_OMNI_BASE_IMG)' >&2; exit 1; }
	$(PODMAN) build \
	  --target serve \
	  --tag '$(VLLM_OMNI_IMG)' \
	  --build-arg 'VLLM_IMAGE=$(VLLM_OMNI_BASE_IMG)' \
	  --build-arg 'VLLM_OMNI_VERSION=$(VLLM_OMNI_VERSION)' \
	  --build-arg 'VLLM_OMNI_WHL_URL=$(VLLM_OMNI_WHL_URL)' \
	  --build-arg 'VLLM_OMNI_WHL_SHA256=$(VLLM_OMNI_WHL_SHA256)' \
	  --build-arg 'GPU_TARGETS=$(GPU_TARGETS)' \
	  --layers \
	  --pull=never \
	  $(PODMAN_BUILD_ARGS) \
	  --file engines/vllm-omni/Containerfile.rocm engines/vllm-omni
	@echo "built: $(VLLM_OMNI_IMG)  (vllm-omni=$(VLLM_OMNI_VERSION), base=$(VLLM_OMNI_BASE_IMG))"
	$(call maybe_sbom,$(VLLM_OMNI_IMG))
	@$(PODMAN) image inspect --format 'image id: {{.Id}}{{"\n"}}digest:   {{.Digest}}{{"\n"}}' '$(VLLM_OMNI_IMG)'

vllm-omni/run: ## Run vllm-omni on the host: MODEL=<hf-or-path> [VLLM_OMNI_IMG=... PORT=<p> DEVICE=0 EXTRA_ARGS=... PODMAN_RUN_ARGS=...]
	@test -n "$(MODEL)" || { echo "MODEL=<hf-model-or-path> is required" >&2; exit 2; }
	@echo ">> pin to ROCm device $(DEVICE) (ROCR_VISIBLE_DEVICES) -- VERIFY it is IDLE before running <<"
	$(PODMAN) run --rm -d --name 'vllm-omni-$(PORT)' \
	  $(GPU_FLAGS_rocm) \
	  -e 'ROCR_VISIBLE_DEVICES=$(DEVICE)' \
	  $(if $(wildcard $(MODELS)),-v '$(MODELS):/models:ro',) \
	  --network host \
	  $(PODMAN_RUN_ARGS) \
	  '$(VLLM_OMNI_IMG)' \
	    $(MODEL) \
	    --host 127.0.0.1 --port $(PORT) $(EXTRA_ARGS)
	@echo "vLLM-Omni serving on 127.0.0.1:$(PORT)"

vllm-omni-run: vllm-omni/run
