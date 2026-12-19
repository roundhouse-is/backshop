# engines/infinity/infinity.mk: Infinity embedding server on the torch-only
# ROCm image (`make vllm WITH_VLLM=0`).
#
# Build context: this directory, so `podman build --file
# engines/infinity/Containerfile.rocm engines/infinity` works without Make
# given the build args below.

# --- Infinity configuration --------------------------------------------------
INFINITY_BASE_IMG ?= $(IMAGE_REGISTRY)/pytorch:$(ROCM_TAG)
INFINITY_IMG      ?= $(IMAGE_REGISTRY)/infinity:$(INFINITY_VERSION)-$(ROCM_TAG)

CLEAN_REPOS += infinity

.PHONY: infinity

##@ Infinity

infinity: ## Build Infinity on the torch-only ROCm image: [INFINITY_VERSION=... INFINITY_BASE_IMG=... SBOM=1]
	@$(PODMAN) image exists '$(INFINITY_BASE_IMG)' \
	  || { printf '%s missing: build it with `make pytorch`\n' '$(INFINITY_BASE_IMG)' >&2; exit 1; }
	$(PODMAN) build \
	  --tag '$(INFINITY_IMG)' \
	  --build-arg 'PYTORCH_IMAGE=$(INFINITY_BASE_IMG)' \
	  --build-arg 'INFINITY_VERSION=$(INFINITY_VERSION)' \
	  --build-arg 'INFINITY_WHL_URL=$(INFINITY_WHL_URL)' \
	  --build-arg 'INFINITY_WHL_SHA256=$(INFINITY_WHL_SHA256)' \
	  --build-arg 'INFINITY_TRANSFORMERS=$(INFINITY_TRANSFORMERS)' \
	  --build-arg 'GPU_TARGETS=$(GPU_TARGETS)' \
	  --layers \
	  --pull=never \
	  $(PODMAN_BUILD_ARGS) \
	  --file engines/infinity/Containerfile.rocm engines/infinity
	@echo "built: $(INFINITY_IMG)  (infinity=$(INFINITY_VERSION), base=$(INFINITY_BASE_IMG))"
	@[ "$(SBOM)" = "1" ] && $(MAKE) --no-print-directory sbom IMG=$(INFINITY_IMG) || true
	@$(PODMAN) image inspect --format 'image id: {{.Id}}{{"\n"}}digest:   {{.Digest}}{{"\n"}}' '$(INFINITY_IMG)'
