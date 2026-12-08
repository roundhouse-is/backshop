# mk/runtime.mk: the engine-independent runtime entry points, SBOM attachment and
# housekeeping. Included after the engines so `make help` reads Bootstrap,
# bases, engines, Benchmark, then Runtime.

##@ Runtime

.PHONY: run shell sbom clean clean-images clean/images

run: $(if $(filter npu,$(BACKEND)),flm/run,llamacpp/run) ## Run an engine on the host: dispatches to llamacpp/run (BACKEND=rocm|vulkan) or flm/run (BACKEND=npu)
# A built image, not the llama.cpp one IMG names by default: the toolchain base
# is the debugging target, and a command-line IMG= still wins over this.
shell: private IMG := $(BUILD_IMAGE)
shell: ## Open a shell in a built image for debugging: IMG=<image> (default: the toolchain base) [PODMAN_RUN_ARGS=...]
	$(PODMAN) run --rm -it $(PODMAN_RUN_ARGS) --entrypoint /bin/bash '$(IMG)'
##@ Housekeeping

clean: ## Remove built llama.cpp ref images, both backends (keeps the shared bases + ccache)
	-$(PODMAN) images --filter 'reference=$(IMAGE_REGISTRY)/llamacpp*' --format '{{.ID}}' | sort -u | xargs -r $(PODMAN) rmi -f

clean-images: ## Remove every image this repo builds (all engines + shared bases); ccache volume kept
	-for r in $(CLEAN_REPOS); do \
	   $(PODMAN) images --filter "reference=$(IMAGE_REGISTRY)/$$r*" --format '{{.ID}}'; \
	 done | sort -u | xargs -r $(PODMAN) rmi -f

clean/images: clean-images

##@ SBOM

sbom: ## Attach an SBOM (CycloneDX + SPDX) to a built image: IMG=<ref>
	@$(PODMAN) image exists $(IMG) || { echo "image $(IMG) not found — build it first"; exit 2; }
	@mkdir -p $(SBOM_DIR)
	@base=$$(printf '%s' '$(IMG)' | sed -E 's#^$(IMAGE_REGISTRY)/##; s#[/:]#-#g'); \
	 ctx=$$(mktemp -d); trap 'rm -rf "$$ctx"' EXIT; \
	 echo ">> scanning $(IMG) with containerized syft (SELECTION=all) …"; \
	 printf 'FROM %s\n' '$(IMG)' > $$ctx/Containerfile; \
	 $(PODMAN) build -q --no-cache \
	   --sbom=syft-cyclonedx \
	   --sbom-output=$(SBOM_DIR)/$$base.cdx.json \
	   --sbom-image-output=/usr/share/sbom/sbom.cdx.json \
	   --tag $(IMG)-sbomtmp $$ctx >/dev/null; \
	 printf 'FROM %s\n' '$(IMG)-sbomtmp' > $$ctx/Containerfile; \
	 $(PODMAN) build -q --no-cache \
	   --sbom=syft-spdx \
	   --sbom-output=$(SBOM_DIR)/$$base.spdx.json \
	   --sbom-image-output=/usr/share/sbom/sbom.spdx.json \
	   --tag $(IMG) $$ctx >/dev/null; \
	 $(PODMAN) rmi $(IMG)-sbomtmp >/dev/null 2>&1 || true; \
	 echo "SBOM embedded in image at /usr/share/sbom/{sbom.cdx.json,sbom.spdx.json}"; \
	 echo "SBOM sidecars:"; ls -la $(SBOM_DIR)/$$base.cdx.json $(SBOM_DIR)/$$base.spdx.json
