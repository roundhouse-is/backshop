# Description: Native FP8 WMMA kernel execution on R9700 (gfx1201) discrete GPU
RECIPE_LINEAGE       := vllm
RECIPE_REPO          := magiccodingman/vllm-radiance
RECIPE_REF           ?= main
RECIPE_GPU_TARGETS   ?= gfx1201
RECIPE_EXTRA_CMAKE   ?=
RECIPE_PORTABLE_BINS ?=
