# mk/recipes.mk: the recipe format for forks that dispatch into an engine.
# A recipe is a $(RECIPES_DIR)/<name>.mk spec (or any path passed via RECIPE=...);
# an engine with its own directory and Containerfiles (vllm, lucebox) does not need one.

RECIPES_DIR ?= recipes

.PHONY: recipes recipe recipe/% rocmfpx _dispatch-recipe

##@ Recipes & Specialized Forks

recipes: ## List all available engine recipes in $(RECIPES_DIR)/ [RECIPES_DIR=...]
	@echo "Available recipes in $(RECIPES_DIR)/:"
	@for r in "$(RECIPES_DIR)"/*.mk; do \
	  [ -f "$$r" ] || continue; \
	  name=$$(basename "$$r" .mk); \
	  desc=$$(grep -m1 '^# Description:' "$$r" | sed 's/^# Description:[[:space:]]*//'); \
	  printf "  \033[36mrecipe/%-20s\033[0m %s\n" "$$name" "$$desc"; \
	done

recipe: ## Build an engine from an external recipe file: make recipe RECIPE=/path/to/fork.mk [GPU_TARGETS=...] [REF=...]
	@test -n "$(RECIPE)" || { echo "Error: RECIPE=<path/to/recipe.mk> is required (or use make recipe/<name>)"; exit 2; }
	@test -f "$(RECIPE)" || { echo "Error: recipe '$(RECIPE)' not found."; exit 2; }
	@$(MAKE) --no-print-directory _dispatch-recipe RECIPE='$(RECIPE)' RECIPE_NAME='$(basename $(notdir $(RECIPE)))'

recipe/%: ## Build an engine from a recipe: make recipe/<name> [RECIPES_DIR=...] [GPU_TARGETS=...] [REF=...]
	@test -f "$(RECIPES_DIR)/$*.mk" || { echo "Error: recipe '$(RECIPES_DIR)/$*.mk' not found. Run 'make recipes RECIPES_DIR=$(RECIPES_DIR)' to list available recipes."; exit 2; }
	@$(MAKE) --no-print-directory _dispatch-recipe RECIPE='$(RECIPES_DIR)/$*.mk' RECIPE_NAME='$*'

# The caller wins: a command-line REF (both lineages), VLLM_REF and
# LLAMA_EXTRA_CMAKE_ARGS override the spec, and a GPU_TARGETS from the command
# line or the environment overrides RECIPE_GPU_TARGETS. Everything else the
# caller did not set comes from the recipe.
_dispatch-recipe:
	@echo "==> Building recipe: $(RECIPE_NAME) [lineage: $(RECIPE_LINEAGE)]"
	@case "$(RECIPE_LINEAGE)" in \
	  llamacpp) \
	    $(MAKE) --no-print-directory llamacpp \
	      BACKEND='$(or $(RECIPE_BACKEND),rocm)' \
	      LLAMACPP_REPO='$(RECIPE_REPO)' \
	      REF='$(if $(filter command\ line,$(origin REF)),$(REF),$(RECIPE_REF))' \
	      LLAMA_EXTRA_CMAKE_ARGS='$(if $(filter command\ line,$(origin LLAMA_EXTRA_CMAKE_ARGS)),$(LLAMA_EXTRA_CMAKE_ARGS),$(RECIPE_EXTRA_CMAKE))' \
	      GPU_TARGETS='$(if $(filter command\ line environment,$(GPU_TARGETS_ORIGIN)),$(GPU_TARGETS),$(RECIPE_GPU_TARGETS))' \
	    ;; \
	  vllm) \
	    $(MAKE) --no-print-directory vllm \
	      VLLM_REPO='$(RECIPE_REPO)' \
	      VLLM_REF='$(if $(filter command\ line,$(origin VLLM_REF)),$(VLLM_REF),$(if $(filter command\ line,$(origin REF)),$(REF),$(RECIPE_REF)))' \
	      GPU_TARGETS='$(if $(filter command\ line environment,$(GPU_TARGETS_ORIGIN)),$(GPU_TARGETS),$(RECIPE_GPU_TARGETS))' \
	    ;; \
	  *) \
	    echo "Error: unsupported recipe lineage '$(RECIPE_LINEAGE)' in $(RECIPE)"; exit 1 ;; \
	esac

rocmfpx: recipe/rocmfpx ## Build ROCmFPX (alias for recipe/rocmfpx)
