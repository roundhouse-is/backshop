# mk/bench.mk: benchmarks that span engines. They live here, not in an engine
# file, so no engine's file depends on another engine's variables. Included
# after the engine files, whose targets and images these use.
#
##@ Benchmark

.PHONY: bench/ab bench/npu

# A/B: the bench image of each backend at the same REF, same model, same
# llama-bench arguments. Each backend gets its own micro-batch sweep, because
# their best ubatch differs (docs/guides/backend-ab-benchmark.md).
AB_ROCM_IMG    ?= $(IMAGE_REGISTRY)/llamacpp:$(ROCM_TAG)$(LLAMACPP_FORK_TAG)-$(REF_TAG)-bench
AB_VULKAN_IMG  ?= $(IMAGE_REGISTRY)/llamacpp:$(VULKAN_TAG)$(LLAMACPP_FORK_TAG)-$(REF_TAG)-bench
AB_UBATCH      ?= 256,512,1024
ROCM_UBATCH    ?= $(AB_UBATCH)
VULKAN_UBATCH  ?= $(AB_UBATCH)
AB_BENCH_ARGS  ?= -p 512 -n 128 -d 0,4096,16384 -r 3
AB_COOLDOWN    ?= 10
AB_DIR         ?= $(CURDIR)/bench-results
VK_DEVICE      ?= $(DEVICE)

bench/ab: ## A/B llama-bench, ROCm vs Vulkan, same REF and model: REF=<ref> MODEL=<rel.gguf> [MODELS=<dir> DEVICE=<hipidx> VK_DEVICE=<vkidx> AB_UBATCH=... AB_BENCH_ARGS=...]
	@test -n "$(MODEL)" || { echo "MODEL=<path under $(MODELS)> is required"; exit 2; }
	@$(PODMAN) image exists '$(AB_ROCM_IMG)' || \
	  $(MAKE) --no-print-directory llamacpp/bench BACKEND=rocm REF='$(REF)' IMG='$(AB_ROCM_IMG)'
	@$(PODMAN) image exists '$(AB_VULKAN_IMG)' || \
	  $(MAKE) --no-print-directory llamacpp/bench BACKEND=vulkan REF='$(REF)' IMG='$(AB_VULKAN_IMG)'
	@echo ">> record and settle GPU clocks, IOMMU and TuneD before comparing; VERIFY the GPU is IDLE <<"
	@PODMAN='$(PODMAN)' MODELS='$(MODELS)' MODEL='$(MODEL)' REF_TAG='$(REF_TAG)' AB_DIR='$(AB_DIR)' \
	 ROCM_IMG='$(AB_ROCM_IMG)' VULKAN_IMG='$(AB_VULKAN_IMG)' \
	 ROCM_FLAGS='$(GPU_FLAGS_rocm)' VULKAN_FLAGS='$(GPU_FLAGS_vulkan)' \
	 DEVICE='$(DEVICE)' VK_DEVICE='$(VK_DEVICE)' ROCM_UBATCH='$(ROCM_UBATCH)' VULKAN_UBATCH='$(VULKAN_UBATCH)' \
	 AB_BENCH_ARGS='$(AB_BENCH_ARGS)' AB_COOLDOWN='$(AB_COOLDOWN)' MESA_CACHE='$(MESA_CACHE)' \
	 bash scripts/bench-ab.sh

# --- NPU decode / time-to-first-token bench (`make bench/npu`) ------------------
BENCH_RUNS     ?= 3
BENCH_TOKENS   ?= 128
BENCH_NPU_DIR  ?= $(CURDIR)/bench-results/npu
# WITH_VULKAN=1 also runs llama-bench on the iGPU, alone and then beside the NPU
# (needs MODEL under MODELS, a GGUF; builds the Vulkan bench image if missing).
WITH_VULKAN    ?= 0

bench/npu: ## Decode tok/s and time-to-first-token of flm on the NPU: [FLM_RUNTIME=hrx|xrt FLM_TAG=llama3.2:1b NPU_MODELS=<dir> BENCH_RUNS=3 BENCH_TOKENS=128]; WITH_VULKAN=1 REF=<ref> MODEL=<rel.gguf> adds the iGPU interference run
	@case '$(FLM_RUNTIME)' in hrx|xrt) ;; *) printf 'FLM_RUNTIME must be hrx or xrt (got %s)\n' '$(FLM_RUNTIME)' >&2; exit 2 ;; esac
	@test -e '$(NPU_DEVICE)' || { printf '%s\n' 'NPU device $(NPU_DEVICE) not found: this needs an AMD XDNA2 NPU with the in-kernel amdxdna driver loaded' >&2; exit 2; }
	@$(PODMAN) image exists '$(FLM_IMG)' || $(MAKE) --no-print-directory flm FLM_RUNTIME='$(FLM_RUNTIME)'
	$(if $(filter 1,$(WITH_VULKAN)),@test -n "$(MODEL)" || { echo "WITH_VULKAN=1 needs MODEL=<path under $(MODELS)>"; exit 2; })
	$(if $(filter 1,$(WITH_VULKAN)),@$(PODMAN) image exists '$(AB_VULKAN_IMG)' || $(MAKE) --no-print-directory llamacpp/bench BACKEND=vulkan REF='$(REF)' IMG='$(AB_VULKAN_IMG)')
	@echo ">> flm holds an NPU lock: stop any other flm first <<"
	@PODMAN='$(PODMAN)' FLM_IMG='$(FLM_IMG)' FLM_TAG='$(FLM_TAG)' NPU_MODELS='$(NPU_MODELS)' NPU_FLAGS='$(GPU_FLAGS_npu)' \
	 BENCH_DIR='$(BENCH_NPU_DIR)' PORT='$(PORT)' BENCH_RUNS='$(BENCH_RUNS)' BENCH_TOKENS='$(BENCH_TOKENS)' \
	 BENCH_VULKAN_IMG='$(if $(filter 1,$(WITH_VULKAN)),$(AB_VULKAN_IMG))' VULKAN_FLAGS='$(GPU_FLAGS_vulkan)' \
	 MODELS='$(MODELS)' MODEL='$(MODEL)' VK_DEVICE='$(VK_DEVICE)' \
	 bash scripts/bench-npu.sh
