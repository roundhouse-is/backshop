# site

The backshop website: the landing page and the theme the docs are rendered
with. Static HTML and CSS, self-hosted IBM Plex, no JavaScript on the landing
page, no trackers.

```sh
make site          # from the repository root: build into site/dist
make site/serve    # preview site/dist on 127.0.0.1:4181, without _headers or _redirects
```

How it is laid out, built and deployed to Cloudflare, how to add an engine to
the page, and what is still open before launch:
[`docs/guides/website.md`](../docs/guides/website.md).
