# mk/site.mk: the website. The landing page, its docs theme and the build that
# assembles them with the rendered docs live in site/, with their own Makefile;
# these targets delegate to it. See docs/guides/website.md.

.PHONY: site site/serve site/clean

##@ Website

site: ## Build the landing page and the themed docs into site/dist (the Cloudflare deploy directory)
	$(MAKE) -C site site

site/serve: ## Serve site/dist on 127.0.0.1:4181 (a plain preview, no _headers or _redirects)
	$(MAKE) -C site serve

site/clean: ## Remove the site build output
	$(MAKE) -C site clean
