# engines/loom/loom.mk: HRX Loom on AMD GPUs (bundled libamdf, no ROCm SDK)
# and on Vulkan 1.3 (Koji-pinned Mesa RADV).
#
# Build context: this directory, so `podman build --file
# engines/loom/Containerfile.rocm engines/loom` works without Make.

# --- HRX Loom configuration --------------------------------------------------
# VARIANT=serve ships the minimal native runtime (loom-serve, amdf-info,
# loom-run, loom-compile, libiree.so, libloomc.so); VARIANT=import adds Python
# and hrx-loom[hf] (loom-fetch + huggingface_hub) for acquiring model packages.
LOOM_VARIANT     ?= $(VARIANT)
LOOM_VARIANT_TAG := $(if $(filter import,$(LOOM_VARIANT)),-import,)
LOOM_BACKEND_TAG := $(if $(filter vulkan,$(BACKEND)),vulkan-mesa$(MESA_VERSION),rocm)
LOOM_IMG         ?= $(IMAGE_REGISTRY)/loom:$(LOOM_BACKEND_TAG)-$(LOOM_VERSION)$(LOOM_VARIANT_TAG)
LOOM_DEVICE      ?= $(if $(filter vulkan,$(BACKEND)),vulkan://$(DEVICE),amdgpu://$(DEVICE))

CLEAN_REPOS += loom

.PHONY: loom _loom-rocm _loom-vulkan loom/import loom-import loom/run loom-run

##@ HRX Loom

loom: _loom-$(BACKEND) ## Build HRX Loom: [BACKEND=rocm|vulkan VARIANT=serve|import LOOM_VERSION=... SBOM=1]

_loom-rocm:
	@case '$(LOOM_VARIANT)' in serve|import) ;; *) printf 'LOOM_VARIANT must be serve or import (got %s)\n' '$(LOOM_VARIANT)' >&2; exit 2 ;; esac
	$(PODMAN) build \
	  --target $(LOOM_VARIANT) \
	  --tag '$(LOOM_IMG)' \
	  --build-arg 'BUILD_IMAGE=$(FEDORA_BUILD_BASE)' \
	  --build-arg 'RUNTIME_IMAGE=$(FEDORA_RUNTIME_BASE)' \
	  --build-arg 'LOOM_VERSION=$(LOOM_VERSION)' \
	  --build-arg 'LOOM_WHL_URL=$(LOOM_WHL_URL)' \
	  --build-arg 'LOOM_WHL_SHA256=$(LOOM_WHL_SHA256)' \
	  --layers \
	  $(PODMAN_BUILD_ARGS) \
	  --file engines/loom/Containerfile.rocm engines/loom
	@echo "built: $(LOOM_IMG)  (backend=rocm, version=$(LOOM_VERSION), variant=$(LOOM_VARIANT))"
	@[ "$(SBOM)" = "1" ] && $(MAKE) --no-print-directory sbom IMG=$(LOOM_IMG) || true
	@$(PODMAN) image inspect --format 'image id: {{.Id}}{{"\n"}}digest:   {{.Digest}}{{"\n"}}' '$(LOOM_IMG)'

_loom-vulkan:
	@case '$(LOOM_VARIANT)' in serve|import) ;; *) printf 'LOOM_VARIANT must be serve or import (got %s)\n' '$(LOOM_VARIANT)' >&2; exit 2 ;; esac
	$(PODMAN) build \
	  --target $(LOOM_VARIANT) \
	  --tag '$(LOOM_IMG)' \
	  --build-arg 'BUILD_IMAGE=$(FEDORA_BUILD_BASE)' \
	  --build-arg 'RUNTIME_IMAGE=$(FEDORA_RUNTIME_BASE)' \
	  --build-arg 'MESA_VERSION=$(MESA_VERSION)' \
	  --build-arg 'MESA_KOJI=$(MESA_KOJI)' \
	  --build-arg 'MESA_SIGNING_KEY=$(MESA_SIGNING_KEY)' \
	  --build-arg 'LOOM_VERSION=$(LOOM_VERSION)' \
	  --build-arg 'LOOM_WHL_URL=$(LOOM_WHL_URL)' \
	  --build-arg 'LOOM_WHL_SHA256=$(LOOM_WHL_SHA256)' \
	  --layers \
	  $(PODMAN_BUILD_ARGS) \
	  --file engines/loom/Containerfile.vulkan engines/loom
	@echo "built: $(LOOM_IMG)  (backend=vulkan, version=$(LOOM_VERSION), variant=$(LOOM_VARIANT), mesa=$(MESA_VERSION))"
	@[ "$(SBOM)" = "1" ] && $(MAKE) --no-print-directory sbom IMG=$(LOOM_IMG) || true
	@$(PODMAN) image inspect --format 'image id: {{.Id}}{{"\n"}}digest:   {{.Digest}}{{"\n"}}' '$(LOOM_IMG)'

_loom-%:
	@printf 'BACKEND must be one of: %s (got %s)\n' '$(BACKENDS)' '$*' >&2; exit 2

loom/import: ## Build HRX Loom import variant (serve + loom-fetch[hf]): [BACKEND=rocm|vulkan LOOM_VERSION=... SBOM=1]
	@$(MAKE) --no-print-directory loom VARIANT=import BACKEND=$(BACKEND) SBOM=$(SBOM)

loom-import: loom/import

loom/run: ## Run loom-serve on the host: MODELS=<dir> MODEL=<rel-dir-or-json> [BACKEND=rocm|vulkan DEVICE=0 LOOM_DEVICE=... PORT=<p> EXTRA_ARGS=... PODMAN_RUN_ARGS=...]
	@test -n "$(MODEL)" || { echo "MODEL=<path under $(MODELS)> is required" >&2; exit 2; }
	@case '$(BACKEND)' in rocm|vulkan) ;; *) printf 'BACKEND must be one of: %s (got %s)\n' '$(BACKENDS)' '$(BACKEND)' >&2; exit 2 ;; esac
	@echo ">> loom-serve on $(BACKEND) device $(LOOM_DEVICE) — VERIFY it is IDLE before running <<"
	$(if $(filter vulkan,$(BACKEND)),@mkdir -p '$(MESA_CACHE)')
	$(PODMAN) run --rm -d --name 'loom-$(PORT)' \
	  $(GPU_FLAGS_$(BACKEND)) \
	  $(if $(filter vulkan,$(BACKEND)),-e MESA_SHADER_CACHE_DIR=/var/cache/mesa -v '$(MESA_CACHE):/var/cache/mesa') \
	  -v '$(MODELS):/models:ro' \
	  --network host \
	  $(PODMAN_RUN_ARGS) \
	  '$(LOOM_IMG)' \
	    --device='$(LOOM_DEVICE)' \
	    --model="/models/$(MODEL)" \
	    --listen='127.0.0.1:$(PORT)' $(EXTRA_ARGS)
	@echo "serving on 127.0.0.1:$(PORT)"

loom-run: loom/run
