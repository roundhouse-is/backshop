# engines/sdcpp/sdcpp.mk: stable-diffusion.cpp on the ROCm SDK bases and on
# Vulkan (Mesa RADV).
#
# Build context: this directory, so `podman build --file
# engines/sdcpp/Containerfile.rocm engines/sdcpp` works without Make.

# --- stable-diffusion.cpp configuration -------------------------------------
SDCPP_REPO          ?= leejet/stable-diffusion.cpp
SDCPP_REF           ?= master
SDCPP_REF_TAG       := $(subst /,-,$(SDCPP_REF))
SDCPP_FORK_NAME     := $(call repo_slug,$(SDCPP_REPO))
SDCPP_FORK_TAG      := $(if $(filter-out leejet/stable-diffusion.cpp,$(SDCPP_FORK_NAME)),-$(subst /,-,$(SDCPP_FORK_NAME)),)

SD_EXTRA_CMAKE_ARGS ?=
SDCPP_IMG           ?= $(IMAGE_REGISTRY)/sdcpp:$(BACKEND_TAG)$(SDCPP_FORK_TAG)-$(SDCPP_REF_TAG)

CLEAN_REPOS += sdcpp

.PHONY: sdcpp _sdcpp-rocm _sdcpp-vulkan sdcpp/vulkan sdcpp-vulkan sdcpp/run sdcpp-run

##@ stable-diffusion.cpp

sdcpp: _sdcpp-$(BACKEND) ## Build stable-diffusion.cpp: [SDCPP_REF=<ref> BACKEND=rocm|vulkan GPU_TARGETS=... SBOM=1]

sdcpp/vulkan: ## Build stable-diffusion.cpp on Vulkan (Mesa RADV): [SDCPP_REF=<ref> SBOM=1]
	@$(MAKE) --no-print-directory sdcpp BACKEND=vulkan

sdcpp-vulkan: sdcpp/vulkan

_sdcpp-rocm:
	@case '$(SDCPP_REF)' in -*) printf '%s\n' 'SDCPP_REF must not start with "-"' >&2; exit 2 ;; esac
	$(rocm_bases_preflight)
	@cb=$(call cachebust,$(SDCPP_REPO),$(SDCPP_REF)); \
	commit=$$(printf '%s' "$$cb" | grep -xE '[0-9a-f]{40}' || echo unresolved); \
	$(PODMAN) build \
	  --target serve \
	  --tag '$(SDCPP_IMG)' \
	  --build-arg 'BUILD_IMAGE=$(BUILD_IMAGE)' \
	  --build-arg 'RUNTIME_IMAGE=$(RUNTIME_IMAGE)' \
	  --build-arg 'ROCM_PATH=/opt/rocm' \
	  --build-arg 'GPU_TARGETS=$(GPU_TARGETS)' \
	  --build-arg 'SDCPP_REPO=$(SDCPP_REPO)' \
	  --build-arg 'SDCPP_REF=$(SDCPP_REF)' \
	  --build-arg 'SD_EXTRA_CMAKE_ARGS=$(SD_EXTRA_CMAKE_ARGS)' \
	  --build-arg "CACHEBUST=$$cb" \
	  --build-arg "SDCPP_COMMIT=$$commit" \
	  --layers \
	  --pull=never \
	  $(PODMAN_BUILD_ARGS) \
	  --file engines/sdcpp/Containerfile.rocm engines/sdcpp
	@echo "built: $(SDCPP_IMG)  (ref=$(SDCPP_REF), targets=$(GPU_TARGETS))"
	$(call maybe_sbom,$(SDCPP_IMG))

_sdcpp-vulkan:
	@case '$(SDCPP_REF)' in -*) printf '%s\n' 'SDCPP_REF must not start with "-"' >&2; exit 2 ;; esac
	cb=$(call cachebust,$(SDCPP_REPO),$(SDCPP_REF)); \
	commit=$$(printf '%s' "$$cb" | grep -xE '[0-9a-f]{40}' || true); \
	if [ -z "$$commit" ]; then \
	  if [ '$(ALLOW_UNRESOLVED)' = 1 ]; then commit=unresolved; \
	  else printf '%s\n' 'cannot resolve SDCPP_REF to a full commit; give a branch, tag, PR ref or 40-character SHA, or ALLOW_UNRESOLVED=1' >&2; exit 2; fi; \
	fi; \
	$(PODMAN) build \
	  --target serve \
	  --tag '$(SDCPP_IMG)' \
	  --build-arg 'BUILD_IMAGE=$(FEDORA_BUILD_BASE)' \
	  --build-arg 'RUNTIME_IMAGE=$(FEDORA_RUNTIME_BASE)' \
	  --build-arg 'MESA_VERSION=$(MESA_VERSION)' \
	  --build-arg 'MESA_KOJI=$(MESA_KOJI)' \
	  --build-arg 'MESA_SIGNING_KEY=$(MESA_SIGNING_KEY)' \
	  --build-arg 'SDCPP_REPO=$(SDCPP_REPO)' \
	  --build-arg 'SDCPP_REF=$(SDCPP_REF)' \
	  --build-arg 'SD_EXTRA_CMAKE_ARGS=$(SD_EXTRA_CMAKE_ARGS)' \
	  --build-arg "CACHEBUST=$$cb" \
	  --build-arg "SDCPP_COMMIT=$$commit" \
	  --layers \
	  $(PODMAN_BUILD_ARGS) \
	  --file engines/sdcpp/Containerfile.vulkan engines/sdcpp
	@echo "built: $(SDCPP_IMG)  (ref=$(SDCPP_REF), mesa=$(MESA_VERSION))"
	$(call maybe_sbom,$(SDCPP_IMG))

_sdcpp-%:
	@printf 'BACKEND must be one of: %s (got %s)\n' '$(BACKENDS)' '$*' >&2; exit 2

sdcpp/run: ## Run sd-server on the host: SDCPP_IMG=<img> MODELS=<dir> MODEL=<rel.gguf> DEVICE=<idx> PORT=<p> [BACKEND=rocm|vulkan EXTRA_ARGS=... PODMAN_RUN_ARGS=...]
	@test -n "$(MODEL)" || { echo "MODEL=<path under $(MODELS)> is required" >&2; exit 2; }
	@test -n '$(GPU_SELECT_$(BACKEND))' || { printf 'BACKEND must be one of: %s (got %s)\n' '$(BACKENDS)' '$(BACKEND)' >&2; exit 2; }
	@echo ">> pin to $(BACKEND) device $(DEVICE) ($(GPU_SELECT_$(BACKEND))) -- VERIFY it is IDLE before running <<"
	$(if $(filter vulkan,$(BACKEND)),@mkdir -p '$(MESA_CACHE)')
	$(PODMAN) run --rm -d --name 'sdcpp-$(SDCPP_REF_TAG)' \
	  $(GPU_FLAGS_$(BACKEND)) \
	  -e '$(GPU_SELECT_$(BACKEND))=$(DEVICE)' \
	  $(if $(filter vulkan,$(BACKEND)),-e MESA_SHADER_CACHE_DIR=/var/cache/mesa -v '$(MESA_CACHE):/var/cache/mesa') \
	  -v '$(MODELS):/models:ro' \
	  --network host \
	  $(PODMAN_RUN_ARGS) \
	  '$(SDCPP_IMG)' \
	    -m "/models/$(MODEL)" \
	    --listen-ip 127.0.0.1 --listen-port $(PORT) $(EXTRA_ARGS)
	@echo "serving on 127.0.0.1:$(PORT)"

sdcpp-run: sdcpp/run
