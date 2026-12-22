# engines/llamacpp/llamacpp.mk: llama.cpp on the ROCm SDK bases and on Vulkan
# (Mesa RADV), its bench variants, and the portable bundle.
#
# Build context: this directory, so `podman build --file engines/llamacpp/Containerfile.rocm
# engines/llamacpp` works without Make.

# --- serve / bench / video variant -------------------------------------------
VARIANT        ?= serve
VARIANT_TAG    := $(if $(filter bench,$(VARIANT)),-bench,$(if $(filter video,$(VARIANT)),-video,))
# --- llama.cpp configuration -------------------------------------------------
LLAMACPP_REPO  ?= ggml-org/llama.cpp
REF            ?= master
REF_TAG        := $(subst /,-,$(REF))
LLAMACPP_FORK_NAME := $(call repo_slug,$(LLAMACPP_REPO))
LLAMACPP_FORK_TAG  := $(if $(filter-out ggml-org/llama.cpp,$(LLAMACPP_FORK_NAME)),-$(subst /,-,$(LLAMACPP_FORK_NAME)),)

LLAMA_EXTRA_CMAKE_ARGS ?=
# Binaries are statically linked, so each one carries the full GPU device
# code: bench adds only the benchmark tools. LLAMA_BUILD_EXAMPLES=ON builds
# every tool and example (several GB).
LLAMA_BENCH_TARGETS    ?= llama-bench llama-batched-bench
LLAMA_BUILD_EXAMPLES   ?= OFF
IMG            ?= $(IMAGE_REGISTRY)/llamacpp:$(BACKEND_TAG)$(LLAMACPP_FORK_TAG)-$(REF_TAG)$(VARIANT_TAG)
# --- portable tarball extraction ---------------------------------------------
PORTABLE_SRC_IMG  ?= $(IMG)
PORTABLE_BINARIES ?= llama-server llama-cli llama-perplexity llama-quantize
DIST_DIR          ?= $(CURDIR)/dist
LEAK_CHECK_IMG    ?= $(RUNTIME_IMAGE)
##@ llama.cpp

llamacpp: _llamacpp-$(BACKEND) ## Build llama.cpp: REF=<ref> [BACKEND=rocm|vulkan GPU_TARGETS=... VARIANT=serve|bench|video SBOM=1]

llamacpp/vulkan: ## Build llama.cpp on Vulkan (Mesa RADV): REF=<ref> [VARIANT=serve|bench|video SBOM=1]
	@$(MAKE) --no-print-directory llamacpp BACKEND=vulkan

llamacpp-vulkan: llamacpp/vulkan

_llamacpp-rocm:
	@case '$(VARIANT)' in serve|bench|video) ;; *) printf 'VARIANT must be serve, bench or video (got %s)\n' '$(VARIANT)' >&2; exit 2 ;; esac
	@case '$(REF)' in -*) printf '%s\n' 'REF must not start with "-"' >&2; exit 2 ;; esac
	$(rocm_bases_preflight)
	cb=$(call cachebust,$(LLAMACPP_REPO),$(REF)); \
	commit=$$(printf '%s' "$$cb" | grep -xE '[0-9a-f]{40}' || echo unresolved); \
	$(PODMAN) build \
	  --target $(VARIANT) \
	  --tag '$(IMG)' \
	  --build-arg 'BUILD_IMAGE=$(BUILD_IMAGE)' \
	  --build-arg 'RUNTIME_IMAGE=$(RUNTIME_IMAGE)' \
	  --build-arg 'ROCM_PATH=/opt/rocm' \
	  --build-arg 'GPU_TARGETS=$(GPU_TARGETS)' \
	  --build-arg 'LLAMACPP_REPO=$(LLAMACPP_REPO)' \
	  --build-arg 'LLAMACPP_REF=$(REF)' \
	  --build-arg 'LLAMA_BUILD_EXAMPLES=$(LLAMA_BUILD_EXAMPLES)' \
	  --build-arg 'LLAMA_EXTRA_TARGETS=$(if $(filter bench,$(VARIANT)),$(LLAMA_BENCH_TARGETS))' \
	  --build-arg 'LLAMA_EXTRA_CMAKE_ARGS=$(LLAMA_EXTRA_CMAKE_ARGS)' \
	  --build-arg "CACHEBUST=$$cb" \
	  --build-arg "LLAMACPP_COMMIT=$$commit" \
	  --layers \
	  --pull=never \
	  $(PODMAN_BUILD_ARGS) \
	  --file engines/llamacpp/Containerfile.rocm engines/llamacpp
	@echo "built: $(IMG)  (ref=$(REF), variant=$(VARIANT), targets=$(GPU_TARGETS))"
	$(call maybe_sbom,$(IMG))

# The commit label is the ref's full commit, resolved on the host, so the image
# records the source it was built from (checked against HEAD in the build). A
# ref the host cannot resolve fails unless ALLOW_UNRESOLVED=1, which labels the
# image "unresolved".
ALLOW_UNRESOLVED ?= 0

CLEAN_REPOS += llamacpp

.PHONY: llamacpp _llamacpp-rocm _llamacpp-vulkan llamacpp/vulkan llamacpp-vulkan llamacpp/bench llamacpp-bench llamacpp/video llamacpp-video llamacpp/run portable-tarball portable/tarball
_llamacpp-vulkan:
	@case '$(VARIANT)' in serve|bench|video) ;; *) printf 'VARIANT must be serve, bench or video (got %s)\n' '$(VARIANT)' >&2; exit 2 ;; esac
	@case '$(REF)' in -*) printf '%s\n' 'REF must not start with "-"' >&2; exit 2 ;; esac
	cb=$(call cachebust,$(LLAMACPP_REPO),$(REF)); \
	commit=$$(printf '%s' "$$cb" | grep -xE '[0-9a-f]{40}' || true); \
	if [ -z "$$commit" ]; then \
	  if [ '$(ALLOW_UNRESOLVED)' = 1 ]; then commit=unresolved; \
	  else printf '%s\n' 'cannot resolve REF to a full commit; give a branch, tag, PR ref or 40-character SHA, or ALLOW_UNRESOLVED=1' >&2; exit 2; fi; \
	fi; \
	$(PODMAN) build \
	  --target $(VARIANT) \
	  --tag '$(IMG)' \
	  --build-arg 'BUILD_IMAGE=$(FEDORA_BUILD_BASE)' \
	  --build-arg 'RUNTIME_IMAGE=$(FEDORA_RUNTIME_BASE)' \
	  --build-arg 'MESA_VERSION=$(MESA_VERSION)' \
	  --build-arg 'MESA_KOJI=$(MESA_KOJI)' \
	  --build-arg 'MESA_SIGNING_KEY=$(MESA_SIGNING_KEY)' \
	  --build-arg 'LLAMACPP_REPO=$(LLAMACPP_REPO)' \
	  --build-arg 'LLAMACPP_REF=$(REF)' \
	  --build-arg 'LLAMA_BUILD_EXAMPLES=$(LLAMA_BUILD_EXAMPLES)' \
	  --build-arg 'LLAMA_EXTRA_TARGETS=$(if $(filter bench,$(VARIANT)),$(LLAMA_BENCH_TARGETS))' \
	  --build-arg 'LLAMA_EXTRA_CMAKE_ARGS=$(LLAMA_EXTRA_CMAKE_ARGS)' \
	  --build-arg "CACHEBUST=$$cb" \
	  --build-arg "LLAMACPP_COMMIT=$$commit" \
	  --layers \
	  $(PODMAN_BUILD_ARGS) \
	  --file engines/llamacpp/Containerfile.vulkan engines/llamacpp
	@echo "built: $(IMG)  (ref=$(REF), variant=$(VARIANT), mesa=$(MESA_VERSION))"
	$(call maybe_sbom,$(IMG))

_llamacpp-%:
	@printf 'BACKEND must be one of: %s (got %s)\n' '$(BACKENDS)' '$*'; exit 2

llamacpp/bench: ## Build llama.cpp bench variant (serve + llama-bench, llama-batched-bench): REF=<ref> [BACKEND=rocm|vulkan LLAMA_BUILD_EXAMPLES=ON]
	@$(MAKE) --no-print-directory llamacpp VARIANT=bench REF=$(REF) GPU_TARGETS='$(GPU_TARGETS)' SBOM=$(SBOM)
llamacpp-bench: llamacpp/bench

llamacpp/video: ## Build llama.cpp video variant (serve + ffmpeg-free): REF=<ref> [BACKEND=rocm|vulkan SBOM=1]
	@$(MAKE) --no-print-directory llamacpp VARIANT=video BACKEND='$(BACKEND)' REF='$(REF)' GPU_TARGETS='$(GPU_TARGETS)' SBOM='$(SBOM)'
llamacpp-video: llamacpp/video
portable-tarball: ## Extract self-contained ROCm+llama.cpp bundle from a built llamacpp image → dist/*.tar.gz + .sha256: PORTABLE_SRC_IMG=<img> (default IMG)
	@[ "$(BACKEND)" = rocm ] || { echo "portable-tarball bundles the ROCm runtime closure; BACKEND=$(BACKEND) images have none"; exit 2; }
	@PODMAN=$(PODMAN) PORTABLE_SRC_IMG='$(PORTABLE_SRC_IMG)' PORTABLE_BINARIES='$(PORTABLE_BINARIES)' \
	 DIST_DIR='$(DIST_DIR)' FEDORA_VERSION='$(FEDORA_VERSION)' ARCH_TAG='$(ARCH_TAG)' LEAK_CHECK_IMG='$(LEAK_CHECK_IMG)' \
	 bash scripts/portable-tarball.sh

portable/tarball: portable-tarball

llamacpp/run: ## Run llama-server on the host: IMG=<img> MODELS=<dir> MODEL=<rel.gguf> DEVICE=<idx> PORT=<p> [BACKEND=rocm|vulkan EXTRA_ARGS=... PODMAN_RUN_ARGS=...]
	@test -n "$(MODEL)" || { echo "MODEL=<path under $(MODELS)> is required"; exit 2; }
	@test -n '$(GPU_SELECT_$(BACKEND))' || { printf 'BACKEND must be one of: %s (got %s)\n' '$(BACKENDS)' '$(BACKEND)'; exit 2; }
	@echo ">> pin to $(BACKEND) device $(DEVICE) ($(GPU_SELECT_$(BACKEND))) — VERIFY it is IDLE before running <<"
	$(if $(filter vulkan,$(BACKEND)),@mkdir -p '$(MESA_CACHE)')
	$(PODMAN) run --rm -d --name 'llamacpp-$(REF_TAG)' \
	  $(GPU_FLAGS_$(BACKEND)) \
	  -e '$(GPU_SELECT_$(BACKEND))=$(DEVICE)' \
	  $(if $(filter vulkan,$(BACKEND)),-e MESA_SHADER_CACHE_DIR=/var/cache/mesa -v '$(MESA_CACHE):/var/cache/mesa') \
	  -v '$(MODELS):/models:ro' \
	  --network host \
	  $(PODMAN_RUN_ARGS) \
	  '$(IMG)' \
	    --model "/models/$(MODEL)" \
	    -ngl $(NGL) --flash-attn on \
	    --host 127.0.0.1 --port $(PORT) --ctx-size $(MAX_CTX) $(EXTRA_ARGS)
	@echo "serving on 127.0.0.1:$(PORT)"
