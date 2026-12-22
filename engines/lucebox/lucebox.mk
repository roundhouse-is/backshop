# engines/lucebox/lucebox.mk: the Lucebox (luce_server) build graph and its
# upstream pins, beside the Containerfile they configure. This file is the one
# place to bump the ref; the patch script sits in patches/ next to it.

# --- pins ---------------------------------------------------------------------
LUCEBOX_REPO       ?= Luce-Org/lucebox
LUCEBOX_REF        ?= acbe4883f47c9895ca20995368e069866171f211
LUCEBOX_ENABLE_BSA ?= OFF
# Relative to the build context, which is this directory.
LUCEBOX_PATCH      := patches/lucebox.patch.sh

# --- configuration ------------------------------------------------------------
# Defaults to GPU_TARGETS minus the arches luce_server cannot build for
# (gfx1150: rocWMMA gap; CDNA: wave64), so it always fits the shared base.
LUCEBOX_REF_TAG     := $(subst /,-,$(LUCEBOX_REF))
# A fork gets its own slug after the target set, so `LUCEBOX_REPO=me/fork
# LUCEBOX_REF=main` does not overwrite the upstream tag for the same commit.
LUCEBOX_FORK_NAME   := $(call repo_slug,$(LUCEBOX_REPO))
LUCEBOX_FORK_TAG    := $(if $(filter-out Luce-Org/lucebox,$(LUCEBOX_FORK_NAME)),$(subst /,-,$(LUCEBOX_FORK_NAME))-,)
LUCEBOX_UNSUPPORTED := gfx1150 $(subst ;, ,$(CDNA_TARGETS))
LUCEBOX_GPU_TARGETS ?= $(subst $(space),;,$(filter-out $(LUCEBOX_UNSUPPORTED),$(subst ;, ,$(GPU_TARGETS))))
LUCEBOX_ARCH_TAG    := $(subst ;,-,$(LUCEBOX_GPU_TARGETS))
LUCEBOX_IMG         ?= $(IMAGE_REGISTRY)/lucebox:$(LUCEBOX_FORK_TAG)$(LUCEBOX_REF_TAG)-$(LUCEBOX_ARCH_TAG)$(if $(filter ON,$(LUCEBOX_ENABLE_BSA)),-bsa,)
LUCEBOX_IMAGE       ?= ghcr.io/luce-org/lucebox-hub:rocm
DRAFT               ?=

CLEAN_REPOS += lucebox

.PHONY: lucebox _lucebox-build lucebox/run lucebox-run lucebox-pull lucebox/pull

##@ Lucebox

lucebox: _lucebox-build ## Build Lucebox luce_server from source: [LUCEBOX_REF=<sha|tag|branch> LUCEBOX_GPU_TARGETS=... LUCEBOX_ENABLE_BSA=ON]

_lucebox-build:
	$(rocm_bases_preflight)
	@[ -n "$(LUCEBOX_GPU_TARGETS)" ] || { echo "luce_server supports none of GPU_TARGETS=$(GPU_TARGETS) (unsupported: $(LUCEBOX_UNSUPPORTED))"; exit 2; }
	@[ -z "$(filter-out $(subst ;, ,$(GPU_TARGETS)),$(subst ;, ,$(LUCEBOX_GPU_TARGETS)))" ] || \
	  { echo "LUCEBOX_GPU_TARGETS=$(LUCEBOX_GPU_TARGETS) must be a subset of the base's GPU_TARGETS=$(GPU_TARGETS)"; exit 2; }
	$(PODMAN) build \
	  --target serve \
	  --tag '$(LUCEBOX_IMG)' \
	  --build-arg 'BUILD_IMAGE=$(BUILD_IMAGE)' \
	  --build-arg 'RUNTIME_IMAGE=$(RUNTIME_IMAGE)' \
	  --build-arg 'ROCM_PATH=/opt/rocm' \
	  --build-arg 'LUCEBOX_REPO=$(LUCEBOX_REPO)' \
	  --build-arg 'LUCEBOX_REF=$(LUCEBOX_REF)' \
	  --build-arg "CACHEBUST=$(call cachebust,$(LUCEBOX_REPO),$(LUCEBOX_REF))" \
	  --build-arg 'GPU_TARGETS=$(LUCEBOX_GPU_TARGETS)' \
	  --build-arg 'PATCH_SCRIPT=$(LUCEBOX_PATCH)' \
	  --build-arg 'ENABLE_BSA=$(LUCEBOX_ENABLE_BSA)' \
	  --layers \
	  --pull=never \
	  $(PODMAN_BUILD_ARGS) \
	  --file engines/lucebox/Containerfile.rocm engines/lucebox
	@echo "built: $(LUCEBOX_IMG)  (ref=$(LUCEBOX_REF), targets=$(LUCEBOX_GPU_TARGETS), bsa=$(LUCEBOX_ENABLE_BSA))"
	$(call maybe_sbom,$(LUCEBOX_IMG))
lucebox/run: ## Run luce_server on the host: MODEL=<rel.gguf> [DRAFT=<rel.gguf>] DEVICE=<hipidx> PORT=<p> [EXTRA_ARGS=... PODMAN_RUN_ARGS=...]
	@test -n "$(MODEL)" || { echo "MODEL=<path under $(MODELS)> is required"; exit 2; }
	@echo ">> pin to HIP device $(DEVICE) — VERIFY it is IDLE (rocm-smi) before running <<"
	$(PODMAN) run --rm -d --name 'lucebox-$(LUCEBOX_REF_TAG)' \
	  $(GPU_FLAGS_rocm) \
	  -e 'HIP_VISIBLE_DEVICES=$(DEVICE)' \
	  -v '$(MODELS):/models:ro' \
	  --network host \
	  $(PODMAN_RUN_ARGS) \
	  '$(LUCEBOX_IMG)' \
	    "/models/$(MODEL)" \
	    $(if $(DRAFT),--draft "/models/$(DRAFT)" --ddtree,) \
	    --target-device auto:0 --model-name lucebox \
	    --host 127.0.0.1 --port $(PORT) --max-ctx $(MAX_CTX) $(EXTRA_ARGS)
	@echo "serving on 127.0.0.1:$(PORT)"

lucebox-run: lucebox/run

lucebox-pull: ## Pull the published lucebox luce_server image
	$(PODMAN) pull $(LUCEBOX_IMAGE)
	@echo "pulled $(LUCEBOX_IMAGE) — see AGENTS.md §5"

lucebox/pull: lucebox-pull
