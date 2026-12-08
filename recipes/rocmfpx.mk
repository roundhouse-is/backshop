# Description: Low-bit FP4/FP2 GGUF formats and MTP for AMD RDNA/CDNA
RECIPE_LINEAGE       := llamacpp
RECIPE_REPO          := charlie12345/ROCmFPX
RECIPE_REF           ?= main
RECIPE_GPU_TARGETS   ?= gfx1100;gfx1150;gfx1151;gfx1201
RECIPE_EXTRA_CMAKE   ?= -DGGML_HIP_FORCE_MMQ=ON
RECIPE_PORTABLE_BINS ?= llama-server llama-cli llama-perplexity llama-quantize
