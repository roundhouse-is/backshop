.DEFAULT_GOAL := help

.PHONY: help site docs serve plan brand clean

# The public origin, for the docs' link back to the landing page. index.html carries the same
# address in its canonical and Open Graph links; change both together.
SITE_URL ?= https://backshop.roundhouse.is

# The docs renderer, always the latest okf-wiki. With podman, the latest image renders. Without
# it, the latest release from toolchain.sh renders, fetched on every build, which is the case on
# a Cloudflare build image. OKF_WIKI names another okf-wiki binary instead, with
# OKF_WIKI_VENDOR pointing at its built Mermaid bundle.
OKF_WIKI_IMAGE ?= ghcr.io/abn/okf-wiki:latest
OKF_WIKI ?=
OKF_WIKI_VENDOR ?=
TOOLCHAIN := .toolchain
PODMAN ?= podman

PORT ?= 4181
BUILD := build
DIST := dist

RENDER_FLAGS = --base /docs/ --brand backshop --brand-sub docs --title "backshop docs" \
	--sections "architecture:Architecture,adr:Decisions,guides:Guides,reference:Reference" \
	--nav-links "backshop home=$(SITE_URL)/"

ifeq ($(strip $(OKF_WIKI)),)
ifeq ($(shell command -v $(PODMAN) 2>/dev/null),)
OKF_WIKI := $(TOOLCHAIN)/bin/okf-wiki
OKF_WIKI_VENDOR := $(TOOLCHAIN)/mermaid
NEED_TOOLCHAIN := 1
endif
endif

ifeq ($(strip $(OKF_WIKI)),)
RENDER = $(PODMAN) run --rm --pull=newer --network=none --user 0:0 --security-opt label=disable \
	-v "$(abspath ../docs):/content:ro" -v "$(abspath $(BUILD)/theme):/theme:ro" \
	-v "$(abspath $(BUILD)/render):/out" \
	$(OKF_WIKI_IMAGE) render --content /content --out /out --theme /theme $(RENDER_FLAGS)
else
RENDER = $(OKF_WIKI) render --content ../docs --out $(BUILD)/render --theme $(BUILD)/theme \
	$(if $(OKF_WIKI_VENDOR),--vendor $(OKF_WIKI_VENDOR)) $(RENDER_FLAGS)
endif

help: ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-8s\033[0m %s\n", $$1, $$2}'

site: docs ## Build the landing page and the docs into dist/ (the deploy directory)
	rm -rf $(DIST)
	mkdir -p $(DIST)
	cp index.html 404.html styles.css fonts.css robots.txt _headers _redirects $(DIST)/
	cp favicon.svg favicon-32.png apple-touch-icon.png og.png $(DIST)/
	cp -r fonts $(DIST)/fonts
	cp -r $(BUILD)/render/docs $(DIST)/docs

# The theme is staged with the site's fonts and favicon, so each file exists once in the repository.
docs: ## Render ../docs with the backshop theme into build/render
	$(if $(NEED_TOOLCHAIN),./toolchain.sh)
	rm -rf $(BUILD)
	mkdir -p $(BUILD)/render
	cp -r docs-theme $(BUILD)/theme
	cp -r fonts $(BUILD)/theme/assets/fonts
	cp favicon.svg $(BUILD)/theme/assets/favicon.svg
	$(RENDER)

serve: ## Serve dist/ on 127.0.0.1:$(PORT) (a plain preview: _headers and _redirects are not applied)
	python3 -m http.server --bind 127.0.0.1 --directory $(DIST) $(PORT)

plan: ## Redraw the hero plan in index.html from the engine list in scripts/siteplan.py
	python3 -I scripts/siteplan.py

# The results are committed, so `make site` never runs this. uv fetches the one pinned Python
# package the script names; ImageMagick, built with librsvg, writes the PNGs.
brand: ## Redraw the logos, icons and social cards from scripts/brand.py
	uv run --script scripts/brand.py

clean: ## Remove build output
	rm -rf $(BUILD) $(DIST)
