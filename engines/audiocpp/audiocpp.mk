# engines/audiocpp/audiocpp.mk: audio.cpp on the ROCm SDK bases and on
# Vulkan (Mesa RADV).
#
# Build context: this directory, so `podman build --file
# engines/audiocpp/Containerfile.rocm engines/audiocpp` works without Make.

# --- audio.cpp configuration ------------------------------------------------
AUDIOCPP_REPO             ?= 0xShug0/audio.cpp
AUDIOCPP_REF              ?= main
AUDIOCPP_REF_TAG          := $(subst /,-,$(AUDIOCPP_REF))
AUDIOCPP_FORK_NAME        := $(call repo_slug,$(AUDIOCPP_REPO))
AUDIOCPP_FORK_TAG         := $(if $(filter-out 0xShug0/audio.cpp,$(AUDIOCPP_FORK_NAME)),-$(subst /,-,$(AUDIOCPP_FORK_NAME)),)

AUDIOCPP_MODEL_SET        ?= full
AUDIOCPP_MODELS           ?=
AUDIOCPP_EXTRA_CMAKE_ARGS ?=
AUDIOCPP_FAMILY           ?=
AUDIOCPP_CONFIG           ?=
AUDIOCPP_IMG              ?= $(IMAGE_REGISTRY)/audiocpp:$(BACKEND_TAG)$(AUDIOCPP_FORK_TAG)-$(AUDIOCPP_REF_TAG)

CLEAN_REPOS += audiocpp

.PHONY: audiocpp _audiocpp-rocm _audiocpp-vulkan audiocpp/vulkan audiocpp-vulkan audiocpp/run audiocpp-run

##@ audio.cpp

audiocpp: _audiocpp-$(BACKEND) ## Build audio.cpp: [AUDIOCPP_REF=<ref> BACKEND=rocm|vulkan GPU_TARGETS=... SBOM=1]

audiocpp/vulkan: ## Build audio.cpp on Vulkan (Mesa RADV): [AUDIOCPP_REF=<ref> SBOM=1]
	@$(MAKE) --no-print-directory audiocpp BACKEND=vulkan

audiocpp-vulkan: audiocpp/vulkan

_audiocpp-rocm:
	@case '$(AUDIOCPP_REF)' in -*) printf '%s\n' 'AUDIOCPP_REF must not start with "-"' >&2; exit 2 ;; esac
	$(rocm_bases_preflight)
	cb=$(call cachebust,$(AUDIOCPP_REPO),$(AUDIOCPP_REF)); \
	commit=$$(printf '%s' "$$cb" | grep -xE '[0-9a-f]{40}' || echo unresolved); \
	$(PODMAN) build \
	  --target serve \
	  --tag '$(AUDIOCPP_IMG)' \
	  --build-arg 'BUILD_IMAGE=$(BUILD_IMAGE)' \
	  --build-arg 'RUNTIME_IMAGE=$(RUNTIME_IMAGE)' \
	  --build-arg 'ROCM_PATH=/opt/rocm' \
	  --build-arg 'GPU_TARGETS=$(GPU_TARGETS)' \
	  --build-arg 'AUDIOCPP_REPO=$(AUDIOCPP_REPO)' \
	  --build-arg 'AUDIOCPP_REF=$(AUDIOCPP_REF)' \
	  --build-arg 'AUDIOCPP_MODEL_SET=$(AUDIOCPP_MODEL_SET)' \
	  --build-arg 'AUDIOCPP_MODELS=$(AUDIOCPP_MODELS)' \
	  --build-arg 'AUDIOCPP_EXTRA_CMAKE_ARGS=$(AUDIOCPP_EXTRA_CMAKE_ARGS)' \
	  --build-arg "CACHEBUST=$$cb" \
	  --build-arg "AUDIOCPP_COMMIT=$$commit" \
	  --layers \
	  --pull=never \
	  $(PODMAN_BUILD_ARGS) \
	  --file engines/audiocpp/Containerfile.rocm engines/audiocpp
	@echo "built: $(AUDIOCPP_IMG)  (ref=$(AUDIOCPP_REF), targets=$(GPU_TARGETS))"
	$(call maybe_sbom,$(AUDIOCPP_IMG))

_audiocpp-vulkan:
	@case '$(AUDIOCPP_REF)' in -*) printf '%s\n' 'AUDIOCPP_REF must not start with "-"' >&2; exit 2 ;; esac
	cb=$(call cachebust,$(AUDIOCPP_REPO),$(AUDIOCPP_REF)); \
	commit=$$(printf '%s' "$$cb" | grep -xE '[0-9a-f]{40}' || true); \
	if [ -z "$$commit" ]; then \
	  if [ '$(ALLOW_UNRESOLVED)' = 1 ]; then commit=unresolved; \
	  else printf '%s\n' 'cannot resolve AUDIOCPP_REF to a full commit; give a branch, tag, PR ref or 40-character SHA, or ALLOW_UNRESOLVED=1' >&2; exit 2; fi; \
	fi; \
	$(PODMAN) build \
	  --target serve \
	  --tag '$(AUDIOCPP_IMG)' \
	  --build-arg 'BUILD_IMAGE=$(FEDORA_BUILD_BASE)' \
	  --build-arg 'RUNTIME_IMAGE=$(FEDORA_RUNTIME_BASE)' \
	  --build-arg 'MESA_VERSION=$(MESA_VERSION)' \
	  --build-arg 'MESA_KOJI=$(MESA_KOJI)' \
	  --build-arg 'MESA_SIGNING_KEY=$(MESA_SIGNING_KEY)' \
	  --build-arg 'AUDIOCPP_REPO=$(AUDIOCPP_REPO)' \
	  --build-arg 'AUDIOCPP_REF=$(AUDIOCPP_REF)' \
	  --build-arg 'AUDIOCPP_MODEL_SET=$(AUDIOCPP_MODEL_SET)' \
	  --build-arg 'AUDIOCPP_MODELS=$(AUDIOCPP_MODELS)' \
	  --build-arg 'AUDIOCPP_EXTRA_CMAKE_ARGS=$(AUDIOCPP_EXTRA_CMAKE_ARGS)' \
	  --build-arg "CACHEBUST=$$cb" \
	  --build-arg "AUDIOCPP_COMMIT=$$commit" \
	  --layers \
	  $(PODMAN_BUILD_ARGS) \
	  --file engines/audiocpp/Containerfile.vulkan engines/audiocpp
	@echo "built: $(AUDIOCPP_IMG)  (ref=$(AUDIOCPP_REF), mesa=$(MESA_VERSION))"
	$(call maybe_sbom,$(AUDIOCPP_IMG))

_audiocpp-%:
	@printf 'BACKEND must be one of: %s (got %s)\n' '$(BACKENDS)' '$*' >&2; exit 2

audiocpp/run: ## Run audiocpp_server on the host: AUDIOCPP_IMG=<img> MODELS=<dir> (AUDIOCPP_CONFIG=<rel.json> | MODEL=<rel> AUDIOCPP_FAMILY=<family>) DEVICE=<idx> PORT=<p> [BACKEND=rocm|vulkan EXTRA_ARGS=... PODMAN_RUN_ARGS=...]
	@test -n "$(AUDIOCPP_CONFIG)" -o -n "$(MODEL)" || { echo "AUDIOCPP_CONFIG=<path under $(MODELS)> or MODEL=<path under $(MODELS)> is required" >&2; exit 2; }
	@if [ -z "$(AUDIOCPP_CONFIG)" ] && [ -z "$(AUDIOCPP_FAMILY)" ]; then echo "AUDIOCPP_FAMILY=<family> is required when using MODEL=" >&2; exit 2; fi
	@test -n '$(GPU_SELECT_$(BACKEND))' || { printf 'BACKEND must be one of: %s (got %s)\n' '$(BACKENDS)' '$(BACKEND)' >&2; exit 2; }
	@echo ">> pin to $(BACKEND) device $(DEVICE) ($(GPU_SELECT_$(BACKEND))) -- VERIFY it is IDLE before running <<"
	$(if $(filter vulkan,$(BACKEND)),@mkdir -p '$(MESA_CACHE)')
	$(PODMAN) run --rm -d --name 'audiocpp-$(AUDIOCPP_REF_TAG)' \
	  $(GPU_FLAGS_$(BACKEND)) \
	  -e '$(GPU_SELECT_$(BACKEND))=$(DEVICE)' \
	  $(if $(filter vulkan,$(BACKEND)),-e MESA_SHADER_CACHE_DIR=/var/cache/mesa -v '$(MESA_CACHE):/var/cache/mesa') \
	  -v '$(MODELS):/models:ro' \
	  --network host \
	  $(PODMAN_RUN_ARGS) \
	  '$(AUDIOCPP_IMG)' \
	    --backend $(if $(filter vulkan,$(BACKEND)),vulkan,hip) \
	    $(if $(AUDIOCPP_CONFIG),--config "/models/$(AUDIOCPP_CONFIG)",--model "/models/$(MODEL)" --family "$(AUDIOCPP_FAMILY)") \
	    --host 127.0.0.1 --port $(PORT) $(EXTRA_ARGS)
	@echo "serving on 127.0.0.1:$(PORT)"

audiocpp-run: audiocpp/run
