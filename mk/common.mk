# mk/common.mk: what every engine shares. Tag naming, the run-time knobs,
# SBOM handling, housekeeping, and the bootstrap targets. Included after
# versions/, because the tags derive from the pins.

# BACKEND selects the llama.cpp GPU backend: rocm (HIP on the ROCm SDK bases)
# or vulkan (Mesa RADV, no ROCm; AGENTS.md §6), and npu for `make run`.
# Every other engine is ROCm.
BACKEND        ?= rocm
BACKENDS       := rocm vulkan

# Where images are named. Every default tag stays localhost/; point this at a
# registry to publish, and every build, run and clean target follows.
IMAGE_REGISTRY ?= localhost

# Image repositories this repository builds, registered by each engine file and
# by mk/bases.mk; `make clean-images` removes exactly these. This reset must stay
# above every file that appends to it.
CLEAN_REPOS    :=

# --- shared helpers -----------------------------------------------------------
# owner/repo (GitHub shorthand) or any git URL -> clone URL / owner/repo slug.
repo_url  = $(if $(findstring ://,$1)$(filter git@% /%,$1),$1,https://github.com/$1.git)
repo_slug = $(patsubst %.git,%,$(if $(findstring ://,$1),$(subst $(space),/,$(wordlist 3,99,$(subst /, ,$1))),$(if $(filter git@%,$1),$(word 2,$(subst :, ,$1)),$1)))
# Resolve a branch/tag/PR ref to its commit on the host, so a moved ref busts
# the source-fetch layer and an unchanged one reuses it. An annotated tag is
# peeled (refs/tags/<ref>^{}) to the commit it points at. A bare commit SHA
# (or no network) resolves to nothing and falls back to the ref itself.
cachebust = $$(GIT_TERMINAL_PROMPT=0 timeout 20 git ls-remote '$(call repo_url,$1)' $(if $(filter HEAD,$2),HEAD,$(if $(filter refs/%,$2),'$2' '$2^{}','refs/heads/$2' 'refs/tags/$2' 'refs/tags/$2^{}' 'refs/$2')) 2>/dev/null | awk '$$2 ~ /\^\{\}$$/ {p=$$1} NR==1 {f=$$1} END {print (p != "" ? p : f)}' | grep . || echo '$2')
# --- ROCm SDK path -----------------------------------------------------------
# Bases are tagged by ROCm version and GPU target set: the runtime base ships
# rocBLAS kernels for exactly these targets (AGENTS.md §3.2).
ARCH_TAG       := $(subst ;,-,$(GPU_TARGETS))
ROCM_TAG       := rocm$(ROCM_VERSION)-$(ARCH_TAG)
# Vulkan images carry SPIR-V shaders, not per-arch device code, so their tag
# names the Mesa build instead of GPU_TARGETS.
VULKAN_TAG     := vulkan-mesa$(MESA_VERSION)
BACKEND_TAG    := $(if $(filter vulkan,$(BACKEND)),$(VULKAN_TAG),$(ROCM_TAG))
# --- SBOM ---------------------------------------------------------------------
SBOM           ?= 0
SBOM_DIR       ?= $(CURDIR)/sbom
SYFT_FILE_METADATA_SELECTION := all
export SYFT_FILE_METADATA_SELECTION
maybe_sbom     = @[ "$(SBOM)" = "1" ] && $(MAKE) --no-print-directory sbom IMG=$(1) || true
# --- run-time knobs (`make run`) ----------------------------------------------
MODELS         ?= /models
MODEL          ?=
DEVICE         ?= 0
PORT           ?= 8090
NGL            ?= 99
MAX_CTX        ?= 8192
# Mesa compiles the Vulkan pipelines on first use; a host directory keeps them
# across container runs.
MESA_CACHE     ?= $(CURDIR)/.cache/mesa

# Escape hatches for the build and run targets. PODMAN_BUILD_ARGS appends to
# every `podman build`, PODMAN_RUN_ARGS appends to the `podman run` of the
# engines' run targets, and EXTRA_ARGS appends to the server command line (after
# the image name). Values split on spaces, so quote the assignment:
# `make run EXTRA_ARGS='--alias qwen --no-webui'`.
PODMAN_BUILD_ARGS ?=
PODMAN_RUN_ARGS   ?=
EXTRA_ARGS        ?=

# GPU passthrough for rootless podman. ROCm needs /dev/kfd and the render
# nodes; Vulkan needs only the render nodes, and keep-groups (crun only)
# carries the host user's render group into the container. label=disable
# makes SELinux relabelling (:z) of mounts unnecessary.
GPU_FLAGS_rocm    := --device /dev/kfd --device /dev/dri \
  --group-add video --group-add render \
  --security-opt seccomp=unconfined \
  --security-opt label=disable
GPU_FLAGS_vulkan  := --device /dev/dri --group-add keep-groups \
  --security-opt label=disable
GPU_SELECT_rocm   := HIP_VISIBLE_DEVICES
GPU_SELECT_vulkan := GGML_VK_VISIBLE_DEVICES
.PHONY: init check fmt lint test

##@ Bootstrap & Quality

init: ## Install git hooks, pre-commit environments, and the OKF CLI
	pre-commit install --install-hooks
	pre-commit install --hook-type commit-msg
	GOBIN="$${GOBIN:-$$HOME/.local/bin}" GOTOOLCHAIN=auto go install github.com/okfcli/okf/cmd/okf@latest

check: ## Full gate: run all pre-commit hooks (docs, hygiene, formats, linters, make matrix)
	pre-commit run --all-files

fmt: ## Auto-fix whitespace, EOF, and line endings
	pre-commit run trailing-whitespace --all-files
	pre-commit run end-of-file-fixer --all-files
	pre-commit run mixed-line-ending --all-files

lint: ## Run every non-mutating check via pre-commit
	pre-commit run --all-files

test: ## Validate the docs bundle and the make dry-run matrix
	pre-commit run okf-validate --all-files
	pre-commit run make-matrix --all-files
