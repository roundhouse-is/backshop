# brand

The backshop mark, wordmark, avatars and social cards. Every file here is drawn by
`../scripts/brand.py`; run `make -C site brand` to redraw them, and do not edit them by hand.
Text is outlined to paths, so no file needs a font.

| File | Size | Use it for |
|---|---|---|
| `mark.svg` | vector, 32 unit grid | The b tile. Any ground, any square slot from 16 px up |
| `mark-on-light.svg`, `mark-on-dark.svg` | vector | The b and its block without the tile, on a light or a dark surface |
| `lockup-on-light.svg`, `.png` | vector, 960 x 220 | The tile and the name on a light surface: README headers, slides, docs |
| `lockup-on-dark.svg`, `.png` | vector, 960 x 220 | The same on a dark surface |
| `wordmark-on-light.svg`, `.png` | vector, 960 x 163 | The name and its block, as the landing page header sets it, on a light surface |
| `wordmark-on-dark.svg`, `.png` | vector, 960 x 163 | The same on a dark surface |
| `avatar-dark.svg`, `.png` | 512 x 512 | The default avatar. It matches the tab icon and the home screen icon |
| `avatar-yellow.svg`, `.png` | 512 x 512 | The repository avatar, where a host has one. It keeps its shape on a dark page, where the dark tile fades into the ground |
| `avatar-light.svg`, `.png` | 512 x 512 | An avatar for a slot that needs a light tile |
| `github-social.png` | 1280 x 640 | The repository's social preview, uploaded in its GitHub settings |
| `github-social-dark.png`, `og-dark.png` | 1280 x 640, 1200 x 630 | The dark versions of the two cards |
| `../favicon.svg`, `../favicon-32.png` | vector, 32 x 32 | The site's tab icon. Published |
| `../apple-touch-icon.png` | 180 x 180, opaque | The site's home screen icon. Published |
| `../og.png` | 1200 x 630 | The site's Open Graph card. Published at `/og.png` |

## Colours

| Name | Hex | Where |
|---|---|---|
| Steel | `#1C1917` | The tile, and ink on a light surface |
| Paper | `#FAFAF9` | The b on the tile, and the light ground |
| Crane yellow | `#FFD800` | The block. A fill only, never text on a light ground |
| Tile edge | `#3A3A40` | The line that keeps the tile visible on a dark ground |
| Dark ground, dark ink | `#111114`, `#F4F4F5` | The dark surface and the name on it |

## Rules

- Clear space: keep half the tile's height free on every side of the mark or the lockup, and the
  height of the letter x around the wordmark.
- Smallest size: the tile at 16 px, the mark without its tile at 24 px, the lockup at 20 px high,
  the wordmark at 12 px high.
- The tile stays steel on every ground. Off the tile on a light surface, the yellow block keeps its
  steel edge. Do not recolour the mark, reset the name in another typeface, or redraw the b.
