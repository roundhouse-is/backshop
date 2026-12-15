#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = ["fonttools[woff]==4.69.1"]
# ///
"""Draw the brand assets: the mark, the wordmark, lockups, avatars, icons and social cards.

    make -C site brand

Everything comes from four places: the b tile below, the tokens and plan styles in styles.css,
IBM Plex in fonts/ and the hero plan in siteplan.py. Text is outlined to paths, so no file needs
a font to draw. uv fetches fontTools; ImageMagick (built with librsvg) writes the PNGs. The
results are committed, and `make site` only copies them.
"""
import pathlib
import re
import subprocess
import sys

from fontTools.pens.boundsPen import BoundsPen
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
from fontTools.ttLib import TTFont

SITE = pathlib.Path(__file__).parent.parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(SITE / "scripts"))
import siteplan  # noqa: E402

# The card copy. index.html carries the same two lines in its hero; change both together.
PURPOSE = ["Container images", "for local AI", "inference on AMD", "hardware."]
TAG = "The heavy repair shop behind the roundhouse."

# Colours and the plan's styles, read from the stylesheet so the assets cannot drift from the page.
CSS = (SITE / "styles.css").read_text()
_DARK = CSS.index("@media (prefers-color-scheme: dark)")


def _tokens(block):
    return dict(re.findall(r"--([\w-]+):\s*([^;]+);", block))


LIGHT = _tokens(CSS[:_DARK])
DARK = LIGHT | _tokens(CSS[_DARK:CSS.index("@media", _DARK + 1)])
PLAN_CSS = "\n".join(re.findall(r"^\.sp-[^\n{]*\{[^\n}]*\}$", CSS, flags=re.M))

STEEL, PAPER, CRANE, EDGE = LIGHT["plate"], LIGHT["plate-text"], LIGHT["crane"], DARK["plate-line"]

_fonts = {}


def num(v):
    return f"{v:.2f}".rstrip("0").rstrip(".")


def outline(face, text, size, x=0, y=0, tracking=0, anchor="start"):
    """Text as path data with its baseline at y. Returns the data, the advance and the ink box."""
    if face not in _fonts:
        _fonts[face] = TTFont(SITE / "fonts" / f"IBMPlex{face}-latin.woff2")
    font = _fonts[face]
    glyphs, cmap, s = font.getGlyphSet(), font.getBestCmap(), size / font["head"].unitsPerEm
    names = [cmap[ord(c)] for c in text]
    steps = [glyphs[n].width * s + tracking * size for n in names]
    x -= {"start": 0, "middle": sum(steps) / 2, "end": sum(steps)}[anchor]
    pen, box = SVGPathPen(glyphs, num), BoundsPen(glyphs)
    for name, step in zip(names, steps):
        for target in (pen, box):
            glyphs[name].draw(TransformPen(target, (s, 0, 0, -s, x, y)))
        x += step
    return pen.getCommands(), sum(steps), box.bounds


def svg(box, body, width=None, label="backshop"):
    x, y, w, h = box
    size = f' width="{width}" height="{round(width * h / w)}"' if width else ""
    aria = f' role="img" aria-label="{label}"' if label else ""
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{num(x)} {num(y)} {num(w)} {num(h)}"'
            f"{size}{aria}>\n{body}\n</svg>\n")


# The mark, on a 32 unit grid: a steel tile, a b, and the block that is its full stop. The tile
# stays dark on every ground. Off the tile, on a light ground, the block takes a steel edge the
# way the wordmark's block does, because crane yellow alone does not hold against paper.
TILE = (f'  <rect width="32" height="32" rx="4" fill="{STEEL}"/>\n'
        f'  <rect x="0.5" y="0.5" width="31" height="31" rx="3.5" fill="none" stroke="{EDGE}"/>\n')
GLYPH_BOX = (7, 6.5, 19, 16.7)


def glyph(ink, block=CRANE, edge=None):
    b = (f'  <rect x="7" y="6.5" width="3.2" height="16.5" fill="{ink}"/>\n'
         f'  <path fill="{ink}" fill-rule="evenodd" d="M13.6 10.8a5.9 6.2 0 1 0 0 12.4a5.9 6.2 0 1 0 0'
         f'-12.4zM13.6 13.9a2.8 3.1 0 1 1 0 6.2a2.8 3.1 0 1 1 0-6.2z"/>\n')
    if edge:
        return b + (f'  <rect x="21.65" y="19.65" width="4.1" height="3.1" fill="{block}" '
                    f'stroke="{edge}" stroke-width="0.5"/>')
    return b + f'  <rect x="21.4" y="19.4" width="4.6" height="3.6" fill="{block}"/>'


# The wordmark, as the landing header sets it: IBM Plex Mono 600 at -0.03em, then the block,
# 0.28em on, 0.78em by 0.44em, standing on the baseline. Drawn at 100 units to the em.
WORD, WORD_ADVANCE, WORD_INK = outline("Mono-600", "backshop", 100, tracking=-0.03)


def wordmark(ink, edge=None):
    x, w, h, e = WORD_ADVANCE + 28, 78, 44, 8.8 if edge else 0
    stroke = f' stroke="{edge}" stroke-width="{e}"' if edge else ""
    body = (f'  <path fill="{ink}" d="{WORD}"/>\n'
            f'  <rect x="{num(x + e / 2)}" y="{num(-h + e / 2)}" width="{num(w - e)}" '
            f'height="{num(h - e)}" fill="{CRANE}"{stroke}/>')
    left, top, _, bottom = WORD_INK
    return (left, top, x + w - left, bottom - top), body


# The lockup: the tile, then the name with no block of its own, since the tile carries it. The
# name shares the tile's baseline (y 23) and, set at 22 units, stands as tall as the tile's b.
LOCKUP_SIZE, LOCKUP_GAP = 22, 9


def lockup(ink):
    k = LOCKUP_SIZE / 100
    x = 32 + LOCKUP_GAP - WORD_INK[0] * k
    body = (f"{TILE}{glyph(PAPER)}\n"
            f'  <path fill="{ink}" transform="translate({num(x)} 23) scale({num(k)})" d="{WORD}"/>')
    return (0, 0, x + WORD_INK[2] * k, 32), body


def avatar(ground, ink, block=CRANE, edge=None):
    """A full-bleed square. The b moves down to the middle, so a round crop leaves even margins."""
    return (0, 0, 32, 32), (f'  <rect width="32" height="32" fill="{ground}"/>\n'
                            f'  <g transform="translate(0 1.15)">\n{glyph(ink, block, edge)}\n  </g>')


def plan(t, at, unit):
    """The hero's compact plan from siteplan.py: its labels outlined, its styles made literal."""
    def label(m):
        cls, x, y, anchor, content = m.groups()
        face, size, tracking = ("Mono-600", 15, -0.03) if cls == "sp-label" else ("Mono-500", 14.5, 0)
        runs = re.findall(r'(?:<tspan class="([\w-]+)">)?([^<]+)(?:</tspan>)?', content)
        x = float(x) - {None: 0, "middle": 0.5, "end": 1}[anchor] * sum(
            outline(face, text, size, tracking=tracking)[1] for _, text in runs)
        out = []
        for run_cls, text in runs:
            d, step, _ = outline(face, text, size, x, float(y), tracking)
            out.append(f'<path class="{run_cls or cls}" d="{d}"/>')
            x += step
        return "".join(out)

    lines = siteplan.draw(siteplan.ENGINES, siteplan.COMPACT).splitlines()[2:-1]
    drawing = re.sub(r'<text class="([\w-]+)" x="([\d.]+)" y="([\d.]+)"(?: text-anchor="(\w+)")?>(.*?)</text>',
                     label, "\n".join("    " + line for line in lines))
    if "<text" in drawing or not PLAN_CSS:
        raise SystemExit("brand.py: the plan's labels or styles no longer match siteplan.py and styles.css")
    style = re.sub(r"var\(--([\w-]+)\)", lambda m: t[m[1]], PLAN_CSS)
    return (f"  <style>\n{style}\n  </style>\n"
            f'  <g transform="translate({num(at[0])} {num(at[1])}) scale({num(unit)})">\n{drawing}\n  </g>')


def card(t, width, height):
    """A social card. The design is 1200 by 630; a wider card gains margin either side."""
    w = width * 630 / height
    left = (1200 - w) / 2
    body = [f'  <rect x="{num(left)}" width="{num(w)}" height="630" fill="{t["bg"]}"/>',
            f'  <g transform="translate(72 64) scale(1.75)">\n{lockup(t["text"])[1]}\n  </g>']
    for i, line in enumerate(PURPOSE):
        d = outline("Sans-700", line, 62, 72, 314 + i * 64, tracking=-0.035)[0]
        body.append(f'  <path fill="{t["text"]}" d="{d}"/>')
    d = outline("Sans-600", TAG, 25, 72, 558, tracking=-0.01)[0]
    body.append(f'  <path fill="{t["text-3"]}" d="{d}"/>')
    # The plan's wall top meets the tile's top (y 64) and its labels sit on the headline's last
    # baseline (y 506), with its right edge on the margin.
    g = siteplan.COMPACT
    ly = 24 + (30 + len(siteplan.ENGINES) * g["pitch"] + 30) + g["label"] + 4
    unit = (506 - 64) / (ly - 24)
    body.append(plan(t, (1128 - 342 * unit, 64 - 24 * unit), unit))
    return (left, 0, w, 630), "\n".join(body)


def write(path, text):
    (SITE / path).parent.mkdir(exist_ok=True)
    (SITE / path).write_text(text)
    print(f"brand.py: {path}")


def png(path, drawing, width, opaque=False):
    """Rasterise at an exact pixel width. No timestamp chunks, so a rerun leaves the bytes alone."""
    box, body = drawing
    subprocess.run(["magick", "-background", "none", "svg:-", "-depth", "8", "-strip",
                    "-define", "png:exclude-chunks=date,time",
                    ("png24:" if opaque else "png32:") + str(SITE / path)],
                   input=svg(box, body, width, None).encode(), check=True)
    print(f"brand.py: {path} ({width} x {round(width * box[3] / box[2])})")


def main():
    tile = ((0, 0, 32, 32), TILE + glyph(PAPER))
    write("favicon.svg", svg(*tile, label=None))
    write("brand/mark.svg", svg(*tile, 256))
    write("brand/mark-on-light.svg", svg(GLYPH_BOX, glyph(STEEL, edge=STEEL), 152))
    write("brand/mark-on-dark.svg", svg(GLYPH_BOX, glyph(PAPER), 152))
    png("favicon-32.png", tile, 32)

    for ground, ink, edge in (("light", LIGHT["text"], LIGHT["crane-edge"]), ("dark", DARK["text"], None)):
        for name, drawing in (("wordmark", wordmark(ink, edge)), ("lockup", lockup(ink))):
            write(f"brand/{name}-on-{ground}.svg", svg(*drawing, 480))
            png(f"brand/{name}-on-{ground}.png", drawing, 960)

    avatars = {"dark": avatar(STEEL, PAPER),
               "light": avatar(LIGHT["bg"], STEEL, edge=STEEL),
               "yellow": avatar(CRANE, STEEL, block=STEEL)}
    for name, drawing in avatars.items():
        write(f"brand/avatar-{name}.svg", svg(*drawing, 512))
        png(f"brand/avatar-{name}.png", drawing, 512, opaque=True)
    png("apple-touch-icon.png", avatars["dark"], 180, opaque=True)

    png("og.png", card(LIGHT, 1200, 630), 1200, opaque=True)
    png("brand/og-dark.png", card(DARK, 1200, 630), 1200, opaque=True)
    png("brand/github-social.png", card(LIGHT, 1280, 640), 1280, opaque=True)
    png("brand/github-social-dark.png", card(DARK, 1280, 640), 1280, opaque=True)


if __name__ == "__main__":
    main()
