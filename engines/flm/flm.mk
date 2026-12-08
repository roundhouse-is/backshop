# engines/flm/flm.mk: FastFlowLM on the AMD XDNA2 NPU, from the pinned,
# signature-checked Copr RPMs. No GPU code and no driver.
#
# Build context: this directory, so `podman build --file engines/flm/Containerfile.npu
# engines/flm` works without Make.

# --- FastFlowLM (AMD XDNA2 NPU) -------------------------------------------------
# The NPU is the amdxdna accel node, not a render node. The model directory is
# mounted read-only at /flm/models (FLM_MODEL_PATH=/flm in the image); it holds
# one directory per model, for example Llama-3.2-1B-NPU2/ with its four files.
FLM_RUNTIME    ?= hrx
FLM_RUNTIME_TAG = $(if $(filter xrt,$(FLM_RUNTIME)),xrt$(XRT_VERSION),hrx$(HRX_VERSION))
FLM_IMG        ?= $(IMAGE_REGISTRY)/flm:$(FLM_VERSION)-$(FLM_RUNTIME_TAG)
FLM_TAG        ?= llama3.2:1b
NPU_DEVICE     ?= /dev/accel/accel0
NPU_MODELS     ?= $(HOME)/.config/flm/models
# memlock must be unlimited: the NPU driver pins the buffers it maps, and flm
# crashes at once under the default limit. keep-groups (crun only) carries the
# host user's render group, which owns the accel node.
GPU_FLAGS_npu  := --device $(NPU_DEVICE) --group-add keep-groups \
  --ulimit memlock=-1:-1 \
  --security-opt label=disable

CLEAN_REPOS += flm

.PHONY: flm _flm-invalid _flm-hrx _flm-xrt flm/xrt flm/run

##@ FastFlowLM (AMD XDNA2 NPU)

flm: $(if $(and $(filter 1,$(words $(FLM_RUNTIME))),$(filter hrx xrt,$(FLM_RUNTIME))),_flm-$(FLM_RUNTIME),_flm-invalid) ## Build the FastFlowLM NPU image from pinned Copr RPMs: [FLM_RUNTIME=hrx|xrt FLM_VERSION=... HRX_VERSION=... XRT_VERSION=... SBOM=1]

_flm-hrx:
	$(PODMAN) build \
	  --target serve \
	  --tag '$(FLM_IMG)' \
	  --build-arg 'BUILD_IMAGE=$(FEDORA_BUILD_BASE)' \
	  --build-arg 'RUNTIME_IMAGE=$(FEDORA_RUNTIME_BASE)' \
	  --build-arg 'COPR_URL=$(COPR_URL)' \
	  --build-arg 'COPR_KEY_URL=$(COPR_KEY_URL)' \
	  --build-arg 'COPR_KEY_FPR=$(COPR_KEY_FPR)' \
	  --build-arg 'FLM_VERSION=$(FLM_VERSION)' \
	  --build-arg 'HRX_VERSION=$(HRX_VERSION)' \
	  --layers \
	  $(PODMAN_BUILD_ARGS) \
	  --file engines/flm/Containerfile.npu engines/flm
	@echo "built: $(FLM_IMG)  (flm=$(FLM_VERSION), hrx=$(HRX_VERSION))"
	$(call maybe_sbom,$(FLM_IMG))
	@$(PODMAN) image inspect --format 'image id: {{.Id}}{{"\n"}}digest:   {{.Digest}}{{"\n"}}' '$(FLM_IMG)'

_flm-xrt:
	$(PODMAN) build \
	  --target serve-xrt \
	  --tag '$(FLM_IMG)' \
	  --build-arg 'BUILD_IMAGE=$(FEDORA_BUILD_BASE)' \
	  --build-arg 'RUNTIME_IMAGE=$(FEDORA_RUNTIME_BASE)' \
	  --build-arg 'COPR_URL=$(COPR_URL)' \
	  --build-arg 'COPR_KEY_URL=$(COPR_KEY_URL)' \
	  --build-arg 'COPR_KEY_FPR=$(COPR_KEY_FPR)' \
	  --build-arg 'FLM_VERSION=$(FLM_VERSION)' \
	  --build-arg 'XRT_VERSION=$(XRT_VERSION)' \
	  --layers \
	  $(PODMAN_BUILD_ARGS) \
	  --file engines/flm/Containerfile.npu engines/flm
	@echo "built: $(FLM_IMG)  (flm=$(FLM_VERSION), xrt=$(XRT_VERSION))"
	@[ "$(SBOM)" = "1" ] && $(MAKE) --no-print-directory sbom IMG=$(FLM_IMG) || true
	@$(PODMAN) image inspect --format 'image id: {{.Id}}{{"\n"}}digest:   {{.Digest}}{{"\n"}}' '$(FLM_IMG)'

_flm-invalid:
	@printf 'FLM_RUNTIME must be hrx or xrt (got %s)\n' '$(FLM_RUNTIME)' >&2; exit 2

flm/xrt: ## Build the FastFlowLM NPU image with the XRT runtime: [FLM_VERSION=... XRT_VERSION=... SBOM=1]
	@$(MAKE) --no-print-directory flm FLM_RUNTIME=xrt SBOM=$(SBOM)

# flm serve on the NPU. The device and model directory are checked here so a
# missing node or model fails with the reason, not with an engine crash.
flm/run: ## Run flm serve on the NPU: FLM_IMG=<img> FLM_TAG=<tag> NPU_MODELS=<dir> [FLM_RUNTIME=hrx|xrt NPU_DEVICE=... PORT=<p> PODMAN_RUN_ARGS=... EXTRA_ARGS=...]
	@case '$(FLM_RUNTIME)' in hrx|xrt) ;; *) printf 'FLM_RUNTIME must be hrx or xrt (got %s)\n' '$(FLM_RUNTIME)' >&2; exit 2 ;; esac
	@test -e '$(NPU_DEVICE)' || { printf '%s\n' 'NPU device $(NPU_DEVICE) not found: this needs an AMD XDNA2 NPU with the in-kernel amdxdna driver loaded (lsmod | grep amdxdna) and its firmware installed' >&2; exit 2; }
	@test -d '$(NPU_MODELS)' || { printf '%s\n' 'NPU_MODELS=$(NPU_MODELS) is not a directory: it must hold one directory per model, each with config.json, model.q4nx, tokenizer.json and tokenizer_config.json' >&2; exit 2; }
	@echo ">> flm on $(NPU_DEVICE), model $(FLM_TAG) from $(NPU_MODELS): flm holds an NPU lock, so stop any other flm first <<"
# Fail fast on a stack flm cannot serve on (a low memlock limit is the common one;
# flm validate also reports the kernel, firmware and device state).
	@out=$$($(PODMAN) run --rm $(GPU_FLAGS_npu) '$(FLM_IMG)' validate --json 2>&1) \
	  || { printf '%s\n' "$$out" >&2; printf '%s\n' 'flm validate is not ready: fix the host stack (memlock_ok, kernel_ok, all_fw_ok, amd_device_found) before serving' >&2; exit 2; }
	$(PODMAN) run --rm -d --name 'flm-$(PORT)' \
	  $(GPU_FLAGS_npu) \
	  -v '$(NPU_MODELS):/flm/models:ro' \
	  --network host \
	  $(PODMAN_RUN_ARGS) \
	  '$(FLM_IMG)' \
	    serve '$(FLM_TAG)' --host 127.0.0.1 --port $(PORT) $(EXTRA_ARGS)
	@echo "serving on 127.0.0.1:$(PORT)"
