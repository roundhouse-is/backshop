# mk/bases.mk: the shared ROCm SDK lineage (bases/rocm/Containerfile) and the
# SDK tarball that feeds it. The only base more than one engine shares.

ROCM_TARBALL    := therock-dist-linux-$(FAMILY)-$(ROCM_VERSION).tar.gz
ROCM_IS_NIGHTLY := $(if $(findstring a,$(ROCM_VERSION)),1,0)
ifeq ($(LINE_IS_GOFORWARD),1)
  ifeq ($(ROCM_IS_NIGHTLY),0)
    ROCM_URL := https://stable.repo.amd.com/rocm/core/tarball/$(ROCM_TARBALL)
  else ifeq ($(ROCM_SERIES),7.15)
    ROCM_URL := https://rocm.nightlies.amd.com/tarball-multi-arch/$(ROCM_TARBALL)
  else
    ROCM_URL := https://nightly.repo.amd.com/rocm/core/tarball/$(ROCM_TARBALL)
  endif
else
  ROCM_URL := https://rocm.nightlies.amd.com/$(if $(filter multiarch,$(FAMILY)),tarball-multi-arch,tarball)/$(ROCM_TARBALL)
endif
ROCM_DIST      := $(CURDIR)/therock/dist
RUNTIME_IMAGE  ?= $(IMAGE_REGISTRY)/rocm-runtime:$(ROCM_VERSION)-$(ARCH_TAG)
BUILD_IMAGE    ?= $(IMAGE_REGISTRY)/rocm-build:$(ROCM_VERSION)-$(ARCH_TAG)
CLEAN_REPOS += rocm-build rocm-runtime

define rocm_bases_preflight
@$(PODMAN) image exists $(BUILD_IMAGE)   || { echo "$(BUILD_IMAGE) missing — run 'make rocm-fetch bases GPU_TARGETS=$(GPU_TARGETS)'";   exit 2; }
@$(PODMAN) image exists $(RUNTIME_IMAGE) || { echo "$(RUNTIME_IMAGE) missing — run 'make rocm-fetch bases GPU_TARGETS=$(GPU_TARGETS)'"; exit 2; }
endef

.PHONY: bases rocm-build rocm-runtime rocm/build rocm/runtime rocm-fetch rocm/fetch

##@ Shared bases

bases: ## Build both shared ROCm SDK bases (no GPU needed)
	@$(MAKE) --no-print-directory rocm-build
	@$(MAKE) --no-print-directory rocm-runtime
	@echo "ROCm SDK bases ready: $(BUILD_IMAGE) + $(RUNTIME_IMAGE) (family=$(FAMILY))"

rocm-build: ## Build the ROCm toolchain base (--target build): ROCM_VERSION=... GPU_TARGETS=...
	@test -f "$(ROCM_DIST)/$(ROCM_TARBALL)" || { echo "tarball missing — run 'make rocm-fetch' first"; exit 2; }
	$(PODMAN) build --target build --tag '$(BUILD_IMAGE)' \
	  --build-arg 'FEDORA_RUNTIME_BASE=$(FEDORA_RUNTIME_BASE)' \
	  --build-arg 'ROCM_VERSION=$(ROCM_VERSION)' \
	  --build-arg 'THEROCK_TARBALL=$(ROCM_TARBALL)' \
	  --build-arg 'GPU_TARGETS=$(GPU_TARGETS)' \
	  $(PODMAN_BUILD_ARGS) \
	  --file bases/rocm/Containerfile .

rocm-runtime: ## Build the slim ROCm runtime base (--target runtime): ROCM_VERSION=... GPU_TARGETS=...
	@test -f "$(ROCM_DIST)/$(ROCM_TARBALL)" || { echo "tarball missing — run 'make rocm-fetch' first"; exit 2; }
	$(PODMAN) build --target runtime --tag '$(RUNTIME_IMAGE)' \
	  --build-arg 'FEDORA_RUNTIME_BASE=$(FEDORA_RUNTIME_BASE)' \
	  --build-arg 'ROCM_VERSION=$(ROCM_VERSION)' \
	  --build-arg 'THEROCK_TARBALL=$(ROCM_TARBALL)' \
	  --build-arg 'GPU_TARGETS=$(GPU_TARGETS)' \
	  $(PODMAN_BUILD_ARGS) \
	  --file bases/rocm/Containerfile .

rocm/build: rocm-build
rocm/runtime: rocm-runtime

rocm-fetch: ## Fetch the ROCm SDK tarball covering GPU_TARGETS into ./therock/dist/ (FAMILY=... to override)
	@mkdir -p $(ROCM_DIST)
	@if [ -f "$(ROCM_DIST)/$(ROCM_TARBALL)" ]; then \
	   echo "already have $(ROCM_TARBALL)"; \
	 else \
	   echo ">> fetching $(ROCM_URL)"; \
	   curl -fSL -o "$(ROCM_DIST)/$(ROCM_TARBALL).part" "$(ROCM_URL)" \
	     && mv "$(ROCM_DIST)/$(ROCM_TARBALL).part" "$(ROCM_DIST)/$(ROCM_TARBALL)"; \
	 fi
	@ls -lh $(ROCM_DIST)/$(ROCM_TARBALL)

rocm/fetch: rocm-fetch
