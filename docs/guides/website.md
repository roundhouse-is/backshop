---
type: Guide
title: Website
description: How the landing page and the themed docs are built into one static site and deployed to Cloudflare, with the steps still open before launch.
status: draft
tags: [guide, website, docs, cloudflare, deploy]
---

# Website

The public site is one static origin: the landing page at `/` and this docs bundle, rendered by okf-wiki, at `/docs/`. Everything lives in `site/`. The production domain is `backshop.roundhouse.is`.

```mermaid
flowchart LR
    D["docs/<br/>OKF bundle"] --> R["okf-wiki, latest<br/>with site/docs-theme"]
    R --> O["site/dist/docs/"]
    P["site/index.html, 404.html<br/>styles, fonts, _headers"] --> X["site/dist/<br/>the deploy directory"]
    O --> X
    X --> C["Cloudflare Worker<br/>static assets"]
```

## Layout

| Path | Purpose |
|---|---|
| `site/index.html`, `site/404.html` | The landing page and the not-found page. No script and no inline style, which the content security policy relies on |
| `site/styles.css`, `site/fonts.css`, `site/fonts/` | The stylesheet, written phone first, and self-hosted IBM Plex (SIL OFL 1.1, `fonts/OFL.txt`) |
| `site/favicon.svg` | The mark, also copied into the docs theme at build time |
| `site/favicon-32.png`, `site/apple-touch-icon.png`, `site/og.png` | The PNG icons and the Open Graph card the landing page links to. Generated, then committed |
| `site/brand/` | The logos, avatars and social cards for use outside the site, with a `README.md` that says where each goes |
| `site/docs-theme/` | The okf-wiki theme: `tokens.css`, `fonts.css` and the header mark, layered over the renderer's default |
| `site/Makefile` | The whole build: stages the theme, renders the docs, copies everything into `dist/` |
| `site/scripts/siteplan.py` | Draws the hero plan into `index.html` from the list of engines |
| `site/scripts/brand.py` | Draws the brand assets from the mark, the stylesheet's tokens, the fonts and the hero plan |
| `site/_headers` | Response headers, including the content security policies; a static file, copied as it is |
| `site/_redirects` | Where `/source` points; the only place the repository URL is set |
| `site/wrangler.jsonc` | Cloudflare Workers static assets, serving `site/dist` |
| `site/toolchain.sh` | Fetches the latest okf-wiki release for hosts without podman |

## Build and serve

```bash
make site          # render docs/ with the theme, then assemble site/dist
make site/serve    # serve site/dist on 127.0.0.1:4181
make site/clean    # remove site/build and site/dist
```

`make site` is plain make and shell. It stages the theme with the site's fonts and favicon, renders the docs, and copies the landing page, `404.html`, the icons, the Open Graph card, `robots.txt`, `_headers`, `_redirects` and the fonts into `site/dist` with the docs under `docs/`. Nothing is templated: the files in `dist/` are the files in `site/`.

It always renders with the latest okf-wiki. With podman that is the `ghcr.io/abn/okf-wiki:latest` image, pulled when a newer one exists. Without podman, `toolchain.sh` downloads the latest release into `site/.toolchain` on every build and verifies it against the `checksums.txt` published with that release, which is the path a Cloudflare build image takes. Nothing is pinned, so a new renderer release reaches the site on the next build. The theme's `tokens.css` replaces the renderer's whole token file: when a release adds a token, add it there too.

| Variable | Default | Effect |
|---|---|---|
| `SITE_URL` | `https://backshop.roundhouse.is` | The origin of the docs' link back to the landing page. `index.html` carries the same address in its canonical and Open Graph links; change both together |
| `PODMAN` | `podman` | Set it to a path that does not exist to force the toolchain path |
| `OKF_WIKI`, `OKF_WIKI_VENDOR` | empty | Another okf-wiki binary and its Mermaid bundle |
| `PORT` | `4181` | The port `make site/serve` listens on |

`make site/serve` is `python3 -m http.server` on loopback. It is a plain preview: it does not apply `_headers` or `_redirects`, so the content security policy is not enforced and `/source` is not redirected. Cloudflare applies both.

The build output (`site/dist`, `site/build`, `site/.toolchain`) is ignored by git and is never committed.

### Content security policy

`_headers` sets two policies.

| Path | Script | Style | Everything else |
|---|---|---|---|
| `/*`, the landing page | none | this origin only | fonts and images from this origin, nothing else |
| `/docs/*` | this origin, and inline | this origin, and inline | fonts, images and the search index from this origin, `data:` images |

The landing page runs no script, so its policy allows none. The docs renderer writes a few inline scripts (theme, drawer, search set-up) and its diagrams carry inline styles, so the docs allow inline script and style. Allowing them by name rather than by hash keeps `_headers` static: nothing is recomputed when the renderer changes.

## Adding an engine to the page

1. Add its name to `ENGINES` in `site/scripts/siteplan.py` and run `make -C site plan`. Both plan drawings gain a road; nothing else in the layout depends on the number of engines.
2. Copy an `<li class="mx-row">` in `site/index.html` and fill in one `<li class="mx-cell">` per backend the engine has, with the tag shape from [the tag specification](../reference/matrix-and-tags.md) and its `make` command. A backend it does not have stays an empty `is-empty` cell.

Image references on the page use the prefix `ghcr.io/roundhouse-is/`: the names and tags a build with `IMAGE_REGISTRY=ghcr.io/roundhouse-is` produces. The concrete tags in the examples are the ones the pins in `versions/` produce for `GPU_TARGETS=gfx1201`; `make -n <target> IMAGE_REGISTRY=ghcr.io/roundhouse-is` prints them.

## Brand assets

The mark is the b tile in `site/favicon.svg`. `site/scripts/brand.py` draws everything else from it: the mark without its tile, the wordmark, the lockups, the avatars, the PNG icons and the social cards. `site/brand/README.md` lists each file, its size and where it is used.

```bash
make -C site brand    # redraw every asset; needs uv and ImageMagick built with librsvg
```

| Input | What it gives |
|---|---|
| The tile geometry in `brand.py` | The mark, on a 32 unit grid |
| `site/styles.css` | Every colour, and the styles of the plan on the cards |
| `site/fonts/` | IBM Plex, outlined to paths, so no asset needs a font to draw |
| `site/scripts/siteplan.py` | The plan on the social cards, with the same engine list as the hero |

The results are committed and `make site` only copies them, so a Cloudflare build needs neither tool. Run `make -C site brand` after a change to the mark, the tokens, the card copy or the engine list, and commit what it rewrites. A rerun with nothing changed rewrites the same bytes.

Two files are placed by hand, because the site cannot set them: `site/brand/avatar-yellow.png` is the repository avatar where the host has one, and `site/brand/github-social.png` is the repository's social preview in its GitHub settings.

## Deploy

Cloudflare Workers Builds, connected to the repository in the dashboard:

| Setting | Value |
|---|---|
| Root directory | `site` |
| Build command | `make site` |
| Deploy command | `npx wrangler deploy` |
| Preview command | `npx wrangler preview` |

The Worker name in the dashboard must equal `name` in `wrangler.jsonc`, which is `backshop`. Cloudflare Workers Builds does the build, and its preview build on a pull request is the check that the site still builds: no other CI job builds it.

## Before launch

These are owner steps. Until they are done the site is built and checked but not public.

| Step | Why |
|---|---|
| Publish the repository as `roundhouse-is/backshop` on GitHub | `site/_redirects` sends `/source` there, and the recipe GitHub Action is referenced as `roundhouse-is/backshop` |
| Connect Cloudflare Workers Builds and the custom domain `backshop.roundhouse.is` | Nothing is deployed yet |
| Publish the images to `ghcr.io/roundhouse-is` | The page shows `podman pull` commands. No build here pushes to a registry today, so those commands are true only once the images are published |
| Update the example tags when a pin moves | The tags on the page follow `versions/`, and a pulled tag that no longer exists is a broken first step |
