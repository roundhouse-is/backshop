.DEFAULT_GOAL := help

# Build environment for inference engine images: llama.cpp, vLLM and lucebox on
# the shared ROCm SDK lineage, llama.cpp and HRX Loom on Vulkan (Mesa RADV),
# HRX Loom on AMD GPUs via libamdf, and FastFlowLM on the AMD XDNA2 NPU. See
# AGENTS.md for the architecture rationale, the ADRs under docs/adr/, and
# README.md for usage. This file is the entry point: it includes the version
# pins, the shared build graph, then one self-contained file per engine.

SHELL          := /bin/bash

# Personal overrides first, never committed: GPU_TARGETS, ROCM_VERSION,
# ENABLE_CDNA, MODELS, NPU_MODELS, IMAGE_REGISTRY and the escape hatches,
# without editing a tracked file. Every user-overridable pin uses `?=`, so a
# value set here survives the pin files and everything derived from it (FAMILY,
# the torch line) follows. A command-line or environment value still wins.
-include local.mk

PODMAN         ?= podman

# Version pins. Every derived value below reads them, and ROCM_VERSION's
# default lives in versions/amd.mk so the line selection can read it during the
# parse pass (AGENTS.md §3.12, docs/reference/matrix-and-tags.md).
include versions/common.mk
include versions/amd.mk

# A recipe spec is included only when one is being dispatched, so `make recipes`
# and `make <engine>` carry no recipe's variables.
ifneq ($(and $(RECIPE),$(wildcard $(RECIPE))),)
include $(RECIPE)
endif

include mk/common.mk
include mk/bases.mk
include mk/recipes.mk

# One file per engine, each with its own targets, .PHONY list and CLEAN_REPOS
# registration. Order sets the order `make help` prints them in.
include engines/llamacpp/llamacpp.mk
include engines/vllm/vllm.mk
include engines/lucebox/lucebox.mk
include engines/flm/flm.mk
include engines/loom/loom.mk
include engines/infinity/infinity.mk
include engines/diffusers/diffusers.mk
include engines/vllm-omni/vllm-omni.mk
include engines/sdcpp/sdcpp.mk
include engines/audiocpp/audiocpp.mk

# Benchmarks span engines, so they are not an engine's file.
include mk/bench.mk

# Engine-independent runtime, SBOM and housekeeping.
include mk/runtime.mk

# The website: the landing page and the themed docs, built in site/.
include mk/site.mk

# Last: `help` reads $(MAKEFILE_LIST), so it lists every section above it.
include mk/utilities.mk
