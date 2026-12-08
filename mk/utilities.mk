# mk/utilities.mk: the last include, so `make help` lists the utilities after
# every engine section. It reads $(MAKEFILE_LIST) for the section markers.

.PHONY: help print-%

##@ Utilities

help: ## Show this help
	@awk 'BEGIN {FS = ":.*##"; printf "\nUsage:\n  make \033[36m<target>\033[0m\n"} \
	  /^[a-zA-Z0-9_/%-]+:.*?##/ { printf "  \033[36m%-20s\033[0m %s\n", $$1, $$2 } \
	  /^##@/ { printf "\n\033[1m%s\033[0m\n", substr($$0, 5) }' $(MAKEFILE_LIST)

print-%: ## Print a resolved make variable (used by CI): make -s print-IMG
	@echo '$($*)'
