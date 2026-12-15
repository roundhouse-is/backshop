# Description: Strix Halo (gfx1151) MMQ prefill retiling and Wave32 register pressure fix
RECIPE_LINEAGE       := llamacpp
RECIPE_REPO          := halo-box/strix-llama.cpp
RECIPE_REF           ?= master
RECIPE_GPU_TARGETS   ?= gfx1151
RECIPE_EXTRA_CMAKE   ?=
RECIPE_PORTABLE_BINS ?= llama-server llama-cli llama-perplexity
