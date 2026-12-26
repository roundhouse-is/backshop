# versions/amd.mk: every AMD pin. The ROCm SDK version, GPU targets and the SDK
# family derived from them; the two torch lines and their wheels; and the
# FastFlowLM / XDNA2 pins. Included after versions/common.mk, because the NPU
# bases alias the Fedora digests pinned there.
#
# Two torch lines exist because the torch wheel ABI crossed CPython minors:
#   go-forward  whl-next multi-arch, cp314, one wheel set for every arch
#   stable      per-family legacy index,  cp313, one GPU family per image
# See AGENTS.md §3.12.

# --------------------------------------------------------------------------
# Go-forward line (ROCm 10.2.0 GA, stable whl-next multi-arch index).
# Only torch, torchvision and torchaudio are pinned; engines/vllm/torch-stack.sh
# resolves triton and the per-target device wheels from torch's metadata.
# --------------------------------------------------------------------------
GO_FORWARD_VER   := 10.2.0
GO_FORWARD_PY    := 3.14
# The ROCm release the torch wheels were built against. Keep it equal to
# GO_FORWARD_VER; the torch targets warn when ROCM_VERSION differs.
GO_FORWARD_TORCH_ROCM  := 10.2.0
# torch is the series the prebuilt vLLM wheel below was compiled against
# (vLLM extensions only load against that torch ABI).
GO_FORWARD_TORCH       := 2.14.0+rocm$(GO_FORWARD_TORCH_ROCM)
GO_FORWARD_TORCHVISION := 0.29.0+rocm$(GO_FORWARD_TORCH_ROCM)
GO_FORWARD_TORCHAUDIO  := 2.11.0.3+rocm$(GO_FORWARD_TORCH_ROCM)
GO_FORWARD_INDEX       := https://stable.repo.amd.com/rocm/whl-next/
GO_FORWARD_FRAMEWORKS  := https://rocm.frameworks.amd.com/whl-multi-arch/vllm
# vLLM source of truth: the release `make vllm` compiles when no wheel is
# supplied, plus an optional patch from engines/vllm/patches/. v0.35.0
# (2026-12-08) requires torch 2.14.0 and includes #68917 upstream, so no local
# patch is carried.
GO_FORWARD_VLLM_REF   := v0.35.0
GO_FORWARD_VLLM_PATCH :=
# AMD publishes no 0.35 wheel (its newest is 0.32.1.dev0, rocm102, 2026-11-19).
# `make vllm-wheel` builds one from GO_FORWARD_VLLM_REF; set VLLM_WHL to its URL
# (or this pin in local.mk) to reuse it, and auto still runs vllm-check on it.
GO_FORWARD_VLLM_WHL   ?=
GO_FORWARD_AITER_WHL  := $(GO_FORWARD_FRAMEWORKS)/amd-aiter/amd_aiter-0.1.24.post1-cp314-cp314-linux_x86_64.whl

# --------------------------------------------------------------------------
# Stable line (per-family legacy index). The index tops out at
# torch 2.11.0+rocm7.13.0. No prebuilt vLLM wheel exists for this line, so
# `make vllm` compiles STABLE_VLLM_REF, the newest upstream release that pins
# torch 2.11 (v0.29.0 moves to 2.12).
# The de-vendored torch runs on the SDK base, so STABLE_VER must be a 7.13
# SDK: torch built for 7.13 crashes in HIP init on a 7.14 runtime.
# --------------------------------------------------------------------------
STABLE_VER         := 7.13.0a20260515
STABLE_PY          := 3.13
STABLE_TORCH       := 2.11.0+rocm7.13.0
STABLE_TORCHVISION := 0.26.0+rocm7.13.0
STABLE_TORCHAUDIO  := 2.11.0+rocm7.13.0
STABLE_INDEX_BASE  := https://repo.amd.com/rocm/whl
STABLE_VLLM_REF    := v0.28.0

# flash-attn's Triton AMD build: pure Python, so it carries no torch ABI and
# serves both lines (the file is the same under every family path).
FLASH_ATTN_WHL := https://rocm.frameworks.amd.com/whl/gfx120X-all/flash_attn-2.8.3-py3-none-any.whl

# ROCm series that use the go-forward torch line; anything else is stable.
GO_FORWARD_SERIES := 7.15 10.%

# --------------------------------------------------------------------------
# FastFlowLM image for the AMD XDNA2 NPU (`make flm`, `make flm/xrt`,
# `make run BACKEND=npu`).
# No GPU, no ROCm, no kernel driver: the in-tree amdxdna driver is the host's.
# It builds on the same digest-pinned Fedora bases as the Vulkan image
# (`FEDORA_BUILD_BASE` and `FEDORA_RUNTIME_BASE` in versions/common.mk). The
# user space is pinned RPMs from a Copr project, checked against the project's
# signing key, whose fingerprint is pinned here: a key that does not match the
# pin fails the build. FLM_VERSION names fastflowlm and its runtime package
# (`fastflowlm-hrx` when `FLM_RUNTIME=hrx`, the default; `fastflowlm-xrt` with
# `xrt-base`, `xrt-npu` and `xrt-plugin-amdxdna` when `FLM_RUNTIME=xrt`). All
# versions may name any fc45 build that is still in the Copr repository.
# --------------------------------------------------------------------------
FLM_VERSION      ?= 1.0.17-1.fc45
HRX_VERSION      ?= 0.3.0-8.fc45
XRT_VERSION      ?= 2.28.58-1.fc45
COPR_URL         := https://download.copr.fedorainfracloud.org/results/abn/amd-npu
COPR_KEY_URL     := $(COPR_URL)/pubkey.gpg
# Full fingerprint of the Copr project key (not the short id Koji uses for Mesa).
COPR_KEY_FPR     := A06C4166E5F141EECF36F24C670C2EE221DB8200

# --------------------------------------------------------------------------
# HRX Loom (`make loom BACKEND=rocm|vulkan`).
# The wheel bundles libamdf (AMD GPU/NPU execution directly over /dev/kfd and
# /dev/dri, no ROCm SDK) and dynamically loads the system Vulkan loader for
# Vulkan 1.3 execution. Both backends build on the digest-pinned Fedora bases
# (`FEDORA_BUILD_BASE` and `FEDORA_RUNTIME_BASE` in versions/common.mk), and
# `BACKEND=vulkan` installs the same Koji-pinned Mesa RADV build as llama.cpp.
# The wheel is downloaded from PyPI and checked against its pinned SHA256.
# --------------------------------------------------------------------------
LOOM_VERSION     ?= 0.3.0
LOOM_WHL_URL     ?= https://files.pythonhosted.org/packages/9b/c1/86a4c6bb87d11966dc53990c1063c4dde1e7f3c5cf3efb9e03d5c75c3cc5/hrx_loom-0.3.0-py3-none-manylinux_2_39_x86_64.whl
LOOM_WHL_SHA256  ?= 6252bb0df262351175bdb2c4aaca22ffa63d80d791659aa4d2fa5c92a0af426f

# --------------------------------------------------------------------------
# Infinity embedding server (`make infinity`), layered on the torch-only image
# (`make vllm WITH_VLLM=0`). The wheel is pure Python, downloaded from PyPI and
# checked against its pinned SHA256; its `Requires-Python <3.14` is bypassed by
# a --no-deps install onto the go-forward Python (engines/infinity/README.md).
# INFINITY_TRANSFORMERS pins the transformers line its vision path is tested on.
# --------------------------------------------------------------------------
INFINITY_VERSION      ?= 0.0.80
INFINITY_WHL_URL      ?= https://files.pythonhosted.org/packages/7f/dd/66ce3652550f0dfc5a4ab3e82a36655375f756a86794dbc3054666d4a3cb/infinity_emb-0.0.80-py3-none-any.whl
INFINITY_WHL_SHA256   ?= da974c66d9723f7208ccfc76c1f79aea8b4b2987f36e8fb29b6afd8235f92e77
INFINITY_TRANSFORMERS ?= 4.57.6

# --------------------------------------------------------------------------
# Diffusers inference server (`make diffusers`, `make diffusers/video`),
# layered on the torch-only image (`make pytorch`). Pure-Python wheel pinned
# by SHA256; `-video` extends the base image with video codecs and pipelines.
# --------------------------------------------------------------------------
DIFFUSERS_VERSION    ?= 0.43.0
DIFFUSERS_WHL_URL    ?= https://files.pythonhosted.org/packages/6f/11/c07b85f2de44a3b554531e8f6d227082faf4cbd2715b0d35fbe64ae202be/diffusers-0.43.0-py3-none-any.whl
DIFFUSERS_WHL_SHA256 ?= 8afb8ff1b09d693854de0412d8bdc94fc9e6e6e4efefb2386c616f64a4dc9ac6

# --------------------------------------------------------------------------
# vLLM-Omni multimodal server (`make vllm-omni`), layered on `vllm`
# (`make vllm`) with AITER disabled for RDNA targets (`VLLM_ROCM_USE_AITER=0`).
# --------------------------------------------------------------------------
VLLM_OMNI_VERSION    ?= 0.35.0rc1
VLLM_OMNI_WHL_URL    ?= https://files.pythonhosted.org/packages/19/1b/74113cd34860d409779857a41c10ea933a2927581a9dc218bb663831780d/vllm_omni-0.35.0rc1-py3-none-any.whl
VLLM_OMNI_WHL_SHA256 ?= af11624635648327b5fda967a4642dd7829a0392f6a883e375a506ba15e89526

# --------------------------------------------------------------------------
# ROCm version, GPU targets and the TheRock SDK family that covers them.
# --------------------------------------------------------------------------
ROCM_VERSION  ?= $(GO_FORWARD_VER)
GPU_TARGETS   ?= gfx1100;gfx1150;gfx1151;gfx1201
CDNA_TARGETS  := gfx908;gfx90a;gfx942
ENABLE_CDNA   ?= 0

empty :=
space := $(empty) $(empty)

GPU_TARGETS_ORIGIN := $(origin GPU_TARGETS)

# override: ENABLE_CDNA must also apply when GPU_TARGETS is given on the
# command line. sort deduplicates, so recursive make calls stay idempotent.
ifeq ($(ENABLE_CDNA),1)
override GPU_TARGETS := $(subst $(space),;,$(sort $(subst ;, ,$(GPU_TARGETS) $(CDNA_TARGETS))))
endif

# A single-family target set uses that family's tarball; a mixed set needs
# the multiarch tarball (AGENTS.md §3.10).
family_of = $(if $(filter gfx1100 gfx1101 gfx1102,$1),gfx110X-all,$(if $(filter gfx1200 gfx1201,$1),gfx120X-all,$(if $(filter gfx1150 gfx1151,$1),$1,multiarch)))
GPU_FAMILIES := $(sort $(foreach a,$(subst ;, ,$(GPU_TARGETS)),$(call family_of,$a)))
FAMILY ?= $(if $(filter 1,$(words $(GPU_FAMILIES))),$(GPU_FAMILIES),multiarch)

ROCM_SERIES := $(word 1,$(subst ., ,$(ROCM_VERSION))).$(word 2,$(subst ., ,$(ROCM_VERSION)))
ifneq (,$(filter $(GO_FORWARD_SERIES),$(ROCM_SERIES)))
  LINE_IS_GOFORWARD := 1
else
  LINE_IS_GOFORWARD := 0
endif
