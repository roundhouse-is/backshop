# engines/vllm/vllm.mk: de-vendored vLLM and the torch-only image on the ROCm
# SDK bases, the torch stack build args, and the candidate helper.
#
# Build context: this directory, which holds the Containerfile, torch-stack.sh
# and vllm-check.py, so a direct podman build needs no staging.

# --- vLLM configuration ------------------------------------------------------
WITH_VLLM      ?= 1
VLLM_REPO      ?= vllm-project/vllm
VLLM_REF       ?=
VLLM_VERSION   ?=
# auto: use the prebuilt candidate (versions/amd.mk) when vllm-check.py
# accepts it for this torch and GPU_TARGETS, else compile its upstream commit.
# prebuilt / source force one path. VLLM_REF, a fork or VLLM_VERSION=0.26
# always build from source.
VLLM_SOURCE    ?= auto

VLLM_FORK_NAME := $(call repo_slug,$(VLLM_REPO))
VLLM_FORK_TAG  := $(if $(filter-out vllm-project/vllm,$(VLLM_FORK_NAME)),-$(subst /,-,$(VLLM_FORK_NAME)),)

ifneq ($(VLLM_REF),)
VLLM_SRC_ARGS  := --build-arg 'VLLM_SRC_REPO=$(VLLM_REPO)' --build-arg 'VLLM_SRC_REF=$(VLLM_REF)' --build-arg VLLM_WHEEL_STAGE=wheel-src
VLLM_REF_TAG   := $(VLLM_FORK_TAG)-$(subst /,-,$(VLLM_REF))
else ifneq ($(VLLM_FORK_TAG),)
VLLM_SRC_ARGS  := --build-arg 'VLLM_SRC_REPO=$(VLLM_REPO)' --build-arg VLLM_WHEEL_STAGE=wheel-src
VLLM_REF_TAG   := $(VLLM_FORK_TAG)
else ifeq ($(VLLM_VERSION),0.26)
VLLM_SRC_ARGS  := --build-arg VLLM_SRC_REPO=vllm-project/vllm --build-arg VLLM_SRC_REF=v0.26.0 --build-arg VLLM_WHEEL_STAGE=wheel-src
VLLM_REF_TAG   := -vllm0.26
VLLM_CB_REF    := v0.26.0
else
VLLM_SRC_ARGS  :=
VLLM_REF_TAG   :=
endif
# A built wheel can be reused instead of compiling: VLLM_WHL=<url> (or a
# GO_FORWARD_VLLM_WHL in local.mk) names it, and auto still validates it.
VLLM_WHL       ?=
VLLM_PREBUILT  := $(if $(filter 1,$(LINE_IS_GOFORWARD)),$(or $(VLLM_WHL),$(GO_FORWARD_VLLM_WHL)))
VLLM_FALLBACK_REF := $(if $(filter 1,$(LINE_IS_GOFORWARD)),$(GO_FORWARD_VLLM_REF),$(STABLE_VLLM_REF))
# The go-forward release carries one patch; an explicit ref or fork does not.
VLLM_DEFAULT_PATCH := $(if $(filter 1,$(LINE_IS_GOFORWARD)),$(GO_FORWARD_VLLM_PATCH))
# `make vllm-wheel` builds one wheel from this ref, on this SDK and torch.
VLLM_WHEEL_REF := $(or $(VLLM_REF),$(VLLM_FALLBACK_REF))
VLLM_WHEEL_PATCH := $(if $(VLLM_REF),,$(VLLM_DEFAULT_PATCH))
VLLM_WHEEL_IMG ?= $(IMAGE_REGISTRY)/vllm-wheel:$(subst /,-,$(VLLM_WHEEL_REF))$(if $(VLLM_WHEEL_PATCH),-patched,)
VLLM_FALLBACK  := --build-arg VLLM_SRC_REPO=vllm-project/vllm --build-arg 'VLLM_SRC_REF=$(VLLM_FALLBACK_REF)' --build-arg 'VLLM_SRC_PATCH=$(VLLM_DEFAULT_PATCH)' --build-arg VLLM_WHEEL_STAGE=wheel-src --build-arg "CACHEBUST=$(VLLM_FALLBACK_REF)"
VLLM_VARIANT     ?= $(VARIANT)
VLLM_VARIANT_TAG := $(if $(filter video,$(VLLM_VARIANT)),-video,)
VLLM_TARGET      := $(if $(filter 0,$(WITH_VLLM)),pytorch,$(if $(filter video,$(VLLM_VARIANT)),vllm-video,vllm))
VLLM_IMG       ?= $(IMAGE_REGISTRY)/$(if $(filter 0,$(WITH_VLLM)),pytorch,vllm):$(ROCM_TAG)$(VLLM_REF_TAG)$(if $(filter 0,$(WITH_VLLM)),,$(VLLM_VARIANT_TAG))
# --- torch stack build args for vLLM -------------------------------------------
# torch-stack.sh (in this directory) resolves triton and the device wheels from these pins.
# Go-forward: one multi-arch index, a device extra per GPU target. Stable: the
# family's legacy index (one family per image, AGENTS.md §3.12).
comma := ,
ifeq ($(LINE_IS_GOFORWARD),1)
TORCH_WHEEL_ARGS := \
  --build-arg 'PYVER=$(GO_FORWARD_PY)' \
  --build-arg 'TORCH_INDEX=$(GO_FORWARD_INDEX)' \
  --build-arg 'TORCH_VERSION=$(GO_FORWARD_TORCH)' \
  --build-arg 'TORCHVISION_VERSION=$(GO_FORWARD_TORCHVISION)' \
  --build-arg 'TORCHAUDIO_VERSION=$(GO_FORWARD_TORCHAUDIO)' \
  --build-arg 'TORCH_DEVICE_EXTRAS=$(subst $(space),$(comma),$(addprefix device-,$(subst ;, ,$(GPU_TARGETS))))'
VLLM_WHEEL_ARGS := $(TORCH_WHEEL_ARGS) \
  --build-arg 'FLASH_ATTN_WHL=$(FLASH_ATTN_WHL)' \
  --build-arg 'AITER_WHL=$(GO_FORWARD_AITER_WHL)'
else
TORCH_WHEEL_ARGS := \
  --build-arg 'PYVER=$(STABLE_PY)' \
  --build-arg 'TORCH_INDEX=$(STABLE_INDEX_BASE)/$(FAMILY)/' \
  --build-arg 'TORCH_VERSION=$(STABLE_TORCH)' \
  --build-arg 'TORCHVISION_VERSION=$(STABLE_TORCHVISION)' \
  --build-arg 'TORCHAUDIO_VERSION=$(STABLE_TORCHAUDIO)'
VLLM_WHEEL_ARGS := $(TORCH_WHEEL_ARGS) \
  --build-arg 'FLASH_ATTN_WHL=$(FLASH_ATTN_WHL)'
endif

# vLLM preflight: base images present, and a torch line
# that can serve GPU_TARGETS.
define torch_preflight
$(rocm_bases_preflight)
@if [ "$(LINE_IS_GOFORWARD)" = 1 ]; then \
   [ "$(ROCM_VERSION)" = "$(GO_FORWARD_TORCH_ROCM)" ] || \
     echo "WARNING: ROCm SDK $(ROCM_VERSION) but torch wheels built for $(GO_FORWARD_TORCH_ROCM) (versions/amd.mk GO_FORWARD_TORCH_ROCM)"; \
 elif [ "$(FAMILY)" = multiarch ]; then \
   echo "stable-line torch is per GPU family; GPU_TARGETS=$(GPU_TARGETS) spans several. Pick targets from one family."; exit 2; \
 fi
endef
CLEAN_REPOS += vllm pytorch vllm-wheel

.PHONY: vllm vllm/video vllm-video pytorch vllm-wheel vllm-candidates vllm/candidates vllm/run vllm-run

##@ vLLM

vllm: ## Build vLLM on ROCm SDK base: [VARIANT=serve|video VLLM_SOURCE=auto|prebuilt|source] [VLLM_WHL=<url>] [VLLM_REPO=... VLLM_REF=<ref>] [GPU_TARGETS=...] [WITH_VLLM=0|1 SBOM=1]
	@case '$(VLLM_VARIANT)' in serve|video) ;; *) printf 'VLLM_VARIANT must be serve or video (got %s)\n' '$(VLLM_VARIANT)' >&2; exit 2 ;; esac
	@if [ '$(WITH_VLLM)' = 0 ] && [ '$(VLLM_VARIANT)' = video ]; then printf 'WITH_VLLM=0 (pytorch) has no video variant\n' >&2; exit 2; fi
	$(torch_preflight)
	 build() { $(PODMAN) build \
	   --build-arg 'FEDORA_RUNTIME_BASE=$(FEDORA_RUNTIME_BASE)' \
	   --build-arg 'BUILD_IMAGE=$(BUILD_IMAGE)' \
	   --build-arg 'RUNTIME_IMAGE=$(RUNTIME_IMAGE)' \
	   --build-arg 'GPU_TARGETS=$(GPU_TARGETS)' \
	   --build-arg 'WITH_VLLM=$(WITH_VLLM)' \
	   --build-arg 'VENV=$(if $(filter 0,$(WITH_VLLM)),/opt/pytorch-venv,/opt/vllm-venv)' \
	   $(VLLM_WHEEL_ARGS) \
	   --pull=missing \
	   $(PODMAN_BUILD_ARGS) \
	   --file engines/vllm/Containerfile.rocm "$$@" engines/vllm; }; \
	 prebuilt=(--build-arg 'VLLM_WHL=$(VLLM_PREBUILT)'); \
	 fallback=($(VLLM_FALLBACK)); \
	 mode='$(VLLM_SOURCE)'; \
	 if [ -n '$(if $(VLLM_SRC_ARGS),explicit)' ]; then \
	   mode=source; fallback=($(VLLM_SRC_ARGS) --build-arg "CACHEBUST=$(call cachebust,$(VLLM_REPO),$(or $(VLLM_REF),$(VLLM_CB_REF),HEAD))"); \
	 elif [ '$(WITH_VLLM)' = 0 ]; then \
	   mode=prebuilt; \
	 elif [ -z '$(VLLM_PREBUILT)' ]; then \
	   [ "$$mode" = prebuilt ] && { echo "no prebuilt vLLM wheel for ROCm $(ROCM_VERSION): use VLLM_SOURCE=auto or source"; exit 2; }; \
	   echo ">> no prebuilt vLLM wheel for ROCm $(ROCM_VERSION); compiling $(VLLM_FALLBACK_REF)"; mode=source; \
	 fi; \
	 if [ "$$mode" = auto ]; then \
	   echo ">> checking prebuilt vLLM against torch and GPU_TARGETS: $(notdir $(VLLM_PREBUILT))"; \
	   if build --target closure "$${prebuilt[@]}"; then mode=prebuilt; \
	   else echo ">> prebuilt vLLM rejected (see vllm-check above); compiling $(VLLM_FALLBACK_REF)"; mode=source; fi; \
	 fi; \
	 case "$$mode" in \
	   prebuilt) build --target $(VLLM_TARGET) --tag '$(VLLM_IMG)' "$${prebuilt[@]}" ;; \
	   source)   build --target $(VLLM_TARGET) --tag '$(VLLM_IMG)' "$${fallback[@]}" ;; \
	   *) echo "VLLM_SOURCE must be auto, prebuilt or source"; exit 2 ;; \
	 esac && echo "vllm: $$mode build"
	@echo "built: $(VLLM_IMG)  (repo=$(VLLM_REPO), ref=$(VLLM_REF), WITH_VLLM=$(WITH_VLLM), variant=$(VLLM_VARIANT), targets=$(GPU_TARGETS), rocm=$(ROCM_VERSION))"
	$(call maybe_sbom,$(VLLM_IMG))

vllm/video: ## Build vLLM video variant (vllm + ffmpeg-free + Python video decoders): [VLLM_SOURCE=auto|prebuilt|source GPU_TARGETS=... SBOM=1]
	@$(MAKE) --no-print-directory vllm VARIANT=video GPU_TARGETS='$(GPU_TARGETS)' SBOM='$(SBOM)'
vllm-video: vllm/video

pytorch: ## Build de-vendored PyTorch base image on ROCm SDK base (alias for vllm WITH_VLLM=0)
	@$(MAKE) --no-print-directory vllm WITH_VLLM=0

vllm-wheel: ## Build one vLLM wheel for GPU_TARGETS into dist/ (VLLM_REF=... to override): VLLM_WHL=<that url> reuses it
	$(torch_preflight)
	$(PODMAN) build --target wheel-src --tag '$(VLLM_WHEEL_IMG)' \
	  --build-arg 'FEDORA_RUNTIME_BASE=$(FEDORA_RUNTIME_BASE)' \
	  --build-arg 'BUILD_IMAGE=$(BUILD_IMAGE)' \
	  --build-arg 'RUNTIME_IMAGE=$(RUNTIME_IMAGE)' \
	  --build-arg 'GPU_TARGETS=$(GPU_TARGETS)' \
	  $(TORCH_WHEEL_ARGS) \
	  --build-arg 'VLLM_SRC_REPO=$(VLLM_REPO)' \
	  --build-arg 'VLLM_SRC_REF=$(VLLM_WHEEL_REF)' \
	  --build-arg 'VLLM_SRC_PATCH=$(VLLM_WHEEL_PATCH)' \
	  --build-arg VLLM_WHEEL_STAGE=wheel-src \
	  --build-arg 'CACHEBUST=$(VLLM_WHEEL_REF)' \
	  --pull=missing \
	  $(PODMAN_BUILD_ARGS) \
	  --file engines/vllm/Containerfile.rocm engines/vllm
	@mkdir -p dist
	@$(PODMAN) rm -f vllm-wheel-copy >/dev/null 2>&1 || true
	@$(PODMAN) create --name vllm-wheel-copy '$(VLLM_WHEEL_IMG)' >/dev/null
	@$(PODMAN) cp vllm-wheel-copy:/wheels/ dist/ && mv dist/wheels/*.whl dist/ && rm -rf dist/wheels
	@$(PODMAN) rm vllm-wheel-copy >/dev/null
	@echo "wheel: $$(ls dist/vllm-*.whl)  (ref=$(VLLM_WHEEL_REF), targets=$(GPU_TARGETS))"

vllm-candidates: ## Find the newest prebuilt vLLM wheel + torch pair that passes vllm-check for GPU_TARGETS; prints versions/amd.mk pins
	@$(PODMAN) image exists $(BUILD_IMAGE) || { echo "$(BUILD_IMAGE) missing — run 'make rocm-fetch bases GPU_TARGETS=$(GPU_TARGETS)'"; exit 2; }
	@mkdir -p .cache/vllm-candidates
	$(PODMAN) run --rm -v '$(CURDIR)/scripts:/scripts:ro,z' \
	  -v '$(CURDIR)/engines/vllm/vllm-check.py:/scripts/vllm-check.py:ro,z' \
	  -v '$(CURDIR)/.cache/vllm-candidates:/cache:z' $(BUILD_IMAGE) bash -c '\
	  microdnf install -y --setopt=install_weak_deps=False --nodocs python$(GO_FORWARD_PY) binutils >/dev/null \
	  && venv=/cache/venv-$(GO_FORWARD_PY) \
	  && if [ ! -x "$$venv/bin/uv" ]; then \
	       python$(GO_FORWARD_PY) -m ensurepip >/dev/null \
	       && python$(GO_FORWARD_PY) -m venv "$$venv" \
	       && "$$venv/bin/pip" install -q uv packaging; \
	     fi \
	  && PATH="$$venv/bin:$$PATH" "$$venv/bin/python" /scripts/vllm-candidates.py --index "$(GO_FORWARD_INDEX)" \
	       --frameworks "$(GO_FORWARD_FRAMEWORKS)" --torch-rocm "$(GO_FORWARD_TORCH_ROCM)" \
	       --python "$(GO_FORWARD_PY)" --targets "$(GPU_TARGETS)" --cache /cache'

vllm/candidates: vllm-candidates
TRITON_CACHE ?= $(CURDIR)/.cache/triton

vllm/run: ## Run vLLM on the host: MODEL=<hf-or-path> [VLLM_IMG=...] [PORT=<p>] [DEVICE=0] [TRITON_CACHE=<dir> EXTRA_ARGS=... PODMAN_RUN_ARGS=...]
	@test -n "$(MODEL)" || { echo "MODEL=<hf-model-or-path> is required"; exit 2; }
	@mkdir -p '$(TRITON_CACHE)'
	@echo ">> pin to HIP device $(DEVICE) — persistent Triton cache at $(TRITON_CACHE) <<"
	$(PODMAN) run --rm -d --name 'vllm' \
	  $(GPU_FLAGS_rocm) \
	  -e 'HIP_VISIBLE_DEVICES=$(DEVICE)' \
	  -v '$(TRITON_CACHE):/root/.triton/cache' \
	  $(if $(wildcard $(MODELS)),-v '$(MODELS):/models:ro',) \
	  --network host \
	  $(PODMAN_RUN_ARGS) \
	  '$(VLLM_IMG)' \
	    $(MODEL) \
	    --host 127.0.0.1 --port $(PORT) $(EXTRA_ARGS)
	@echo "vLLM serving on 127.0.0.1:$(PORT)"

vllm-run: vllm/run
