# engines/diffusers/diffusers.mk: Diffusers OpenAI-compatible server on the
# torch-only ROCm image (`make pytorch`), with a layered `-video` extension
# target (`make diffusers/video`).
#
# Build context: this directory, so `podman build --file
# engines/diffusers/Containerfile.rocm engines/diffusers` works without Make
# given the build args below.

# --- Diffusers configuration -------------------------------------------------
DIFFUSERS_BASE_IMG    ?= $(IMAGE_REGISTRY)/pytorch:$(ROCM_TAG)
DIFFUSERS_VARIANT     ?= $(VARIANT)
DIFFUSERS_VARIANT_TAG := $(if $(filter video,$(DIFFUSERS_VARIANT)),-video,)
DIFFUSERS_IMG         ?= $(IMAGE_REGISTRY)/diffusers:$(DIFFUSERS_VERSION)-$(ROCM_TAG)$(DIFFUSERS_VARIANT_TAG)

CLEAN_REPOS += diffusers

.PHONY: diffusers diffusers/video diffusers-video diffusers/test diffusers/run diffusers-run

##@ Diffusers

diffusers: ## Build Diffusers on the torch-only ROCm image: [VARIANT=serve|video DIFFUSERS_VERSION=... DIFFUSERS_BASE_IMG=... SBOM=1]
	@case '$(DIFFUSERS_VARIANT)' in serve|video) ;; *) printf 'DIFFUSERS_VARIANT must be serve or video (got %s)\n' '$(DIFFUSERS_VARIANT)' >&2; exit 2 ;; esac
	@$(PODMAN) image exists '$(DIFFUSERS_BASE_IMG)' \
	  || { printf '%s missing: build it with `make pytorch`\n' '$(DIFFUSERS_BASE_IMG)' >&2; exit 1; }
	$(PODMAN) build \
	  --target $(DIFFUSERS_VARIANT) \
	  --tag '$(DIFFUSERS_IMG)' \
	  --build-arg 'PYTORCH_IMAGE=$(DIFFUSERS_BASE_IMG)' \
	  --build-arg 'DIFFUSERS_VERSION=$(DIFFUSERS_VERSION)' \
	  --build-arg 'DIFFUSERS_WHL_URL=$(DIFFUSERS_WHL_URL)' \
	  --build-arg 'DIFFUSERS_WHL_SHA256=$(DIFFUSERS_WHL_SHA256)' \
	  --build-arg 'GPU_TARGETS=$(GPU_TARGETS)' \
	  --layers \
	  --pull=never \
	  $(PODMAN_BUILD_ARGS) \
	  --file engines/diffusers/Containerfile.rocm engines/diffusers
	@echo "built: $(DIFFUSERS_IMG)  (diffusers=$(DIFFUSERS_VERSION), variant=$(DIFFUSERS_VARIANT), base=$(DIFFUSERS_BASE_IMG))"
	$(call maybe_sbom,$(DIFFUSERS_IMG))
	@$(PODMAN) image inspect --format 'image id: {{.Id}}{{"\n"}}digest:   {{.Digest}}{{"\n"}}' '$(DIFFUSERS_IMG)'

diffusers/video: ## Build Diffusers video extension (H.264 codecs + video pipeline deps): [DIFFUSERS_VERSION=... DIFFUSERS_BASE_IMG=... SBOM=1]
	@$(MAKE) --no-print-directory diffusers VARIANT=video SBOM=$(SBOM)

diffusers-video: diffusers/video

diffusers/test: ## Run rh-diffusers-serve host unit tests
	python3 -m unittest engines/diffusers/tests/test_diffusers_serve.py

diffusers/run: ## Run rh-diffusers-serve on the host: MODELS=<dir> MODEL=<rel-dir> [VARIANT=serve|video DEVICE=0 PORT=<p> EXTRA_ARGS=... PODMAN_RUN_ARGS=...]
	@test -n "$(MODEL)" || { echo "MODEL=<path under $(MODELS)> is required" >&2; exit 2; }
	@echo ">> pin to ROCm device $(DEVICE) (ROCR_VISIBLE_DEVICES) -- VERIFY it is IDLE before running <<"
	$(PODMAN) run --rm -d --name 'diffusers-$(PORT)' \
	  $(GPU_FLAGS_rocm) \
	  -e 'ROCR_VISIBLE_DEVICES=$(DEVICE)' \
	  -v '$(MODELS):/models:ro' \
	  --network host \
	  $(PODMAN_RUN_ARGS) \
	  '$(DIFFUSERS_IMG)' \
	    --listen '127.0.0.1:$(PORT)' \
	    --model '/models/$(MODEL)' $(EXTRA_ARGS)
	@echo "serving on 127.0.0.1:$(PORT)"

diffusers-run: diffusers/run
