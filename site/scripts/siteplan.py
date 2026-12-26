#!/usr/bin/env python3
"""Draw the hero plan (bases, engine roads, roundhouse) into index.html.

Both drawings grow with the lists below: one road per engine plus one open
road. Add a name, run `make -C site plan`, commit the result.

    python3 site/scripts/siteplan.py [--engines a,b,c] [path/to/index.html]

Two layouts are written. The wide one staggers the engines either side of the
crane. The compact one, for narrow columns, stacks them in one line so the
labels stay at a readable size on a phone.
"""
import argparse
import math
import pathlib
import re

BASES = ["rocm-build", "rocm-runtime", "pytorch"]
ENGINES = ["llama.cpp", "sd.cpp", "audio.cpp", "vLLM", "vLLM-Omni", "Lucebox", "HRX Loom", "Infinity", "Diffusers", "FastFlowLM"]
OPEN_ROAD = "your engine"

WIDE = dict(name="wide", width=530, pitch=36, plate_h=22, annex=(10, 112), hall=(122, 262),
            plates=(134, 260), plate_w=98, crane=239, pit=(390, 28), house=(472, 54, 18), label=22)
COMPACT = dict(name="compact", width=344, pitch=32, plate_h=24, annex=(2, 118), hall=(120, 130),
               plates=(144, 144), plate_w=100, crane=126, pit=(254, 18), house=(310, 32, 11), label=24)


def track(o, x1, x2, y):
    o.append(f'<path class="sp-sleeper" d="M{x1:g} {y:g}H{x2:g}"/>')
    o.append(f'<path class="sp-rail" d="M{x1:g} {y - 3:g}H{x2:g}M{x1:g} {y + 3:g}H{x2:g}"/>')


def draw(engines, g):
    top, pitch, ph = 24, g["pitch"], g["plate_h"]
    roads = [top + 30 + i * pitch for i in range(len(engines) + 1)]
    hall_h = roads[-1] - top + 30
    bottom, mid = top + hall_h, top + hall_h / 2
    ax, aw = g["annex"]
    hx, hw = g["hall"]
    px, pw = g["pit"]
    cx, cr, tr = g["house"]
    o = []
    a = o.append
    tid = f'siteplan-{g["name"]}-title'
    a(f'<svg class="sp sp-{g["name"]}" viewBox="0 0 {g["width"]} {bottom + g["label"] + 20:g}" role="img" aria-labelledby="{tid}">')
    a(f'<title id="{tid}">Plan of the shop. An annex holds the base images: {", ".join(BASES)}. '
      f'Engines stand on the roads of the main hall under an overhead crane: {", ".join(engines)}. '
      f'One road is open for your own engine. A track leads out over a transfer table to the roundhouse.</title>')

    # the hall, its roads, the transfer table and the way out
    a(f'<rect class="sp-floor" x="{hx}" y="{top}" width="{hw}" height="{hall_h}"/>')
    for y in roads:
        track(o, hx + 6, px, y)
    a(f'<rect class="sp-pit" x="{px}" y="{top + 10}" width="{pw}" height="{hall_h - 20}"/>')
    a(f'<rect class="sp-table" x="{px + 1.5}" y="{mid - 11:g}" width="{pw - 3}" height="22"/>')
    a(f'<path class="sp-rail" d="M{px + 1} {mid - 3:g}H{px + pw - 1}M{px + 1} {mid + 3:g}H{px + pw - 1}"/>')
    track(o, px + pw, cx - tr, mid)
    a(f'<rect class="sp-wall" x="{hx}" y="{top}" width="{hw}" height="{hall_h}"/>')
    a(f'<path class="sp-crane-rail" d="M{hx} {top + 7}H{hx + hw}M{hx} {bottom - 7}H{hx + hw}"/>')

    # the bases annex
    annex_h = len(BASES) * pitch + 24
    a(f'<rect class="sp-floor" x="{ax}" y="{top}" width="{aw}" height="{annex_h}"/>')
    a(f'<rect class="sp-wall" x="{ax}" y="{top}" width="{aw}" height="{annex_h}"/>')
    for y, name in zip(roads, BASES):
        a(f'<rect class="sp-base" x="{ax + 4}" y="{y - ph / 2:g}" width="{aw - 8}" height="{ph}" rx="2"/>')
        a(f'<text class="sp-base-name" x="{ax + aw / 2:g}" y="{y + 4.5:g}" text-anchor="middle">{name}</text>')

    # engines on their roads, then the open road
    for i, (y, name) in enumerate(zip(roads, engines + [OPEN_ROAD])):
        x = g["plates"][i % 2]
        cls = "sp-open" if i == len(engines) else "sp-engine"
        a(f'<rect class="{cls}" x="{x}" y="{y - ph / 2:g}" width="{g["plate_w"]}" height="{ph}" rx="2"/>')
        a(f'<text class="{cls}-name" x="{x + g["plate_w"] / 2:g}" y="{y + 4.5:g}" text-anchor="middle">{name}</text>')
    a('<g class="sp-crane-travel">')
    a(f'<rect class="sp-crane" x="{g["crane"]}" y="{top + 3}" width="14" height="{hall_h - 6}"/>')
    a(f'<rect class="sp-trolley" x="{g["crane"] - 3}" y="{roads[1] + pitch / 2 - 7:g}" width="20" height="14" rx="1"/>')
    a('</g>')

    # the roundhouse
    def pt(r, deg):
        t = math.radians(deg)
        return cx + r * math.cos(t), mid + r * math.sin(t)

    d = ""
    for i in range(9):
        deg = -110 + i * 27.5
        t = math.radians(deg)
        for off in (-2.2, 2.2):
            ox, oy = -math.sin(t) * off, math.cos(t) * off
            (x1, y1), (x2, y2) = pt(tr + 3, deg), pt(cr - 5, deg)
            d += f"M{x1 + ox:.1f} {y1 + oy:.1f}L{x2 + ox:.1f} {y2 + oy:.1f}"
    a(f'<path class="sp-rail" d="{d}"/>')
    inner = cr * 0.6
    (xi0, yi0), (xo0, yo0) = pt(inner, -124), pt(cr, -124)
    (xi1, yi1), (xo1, yo1) = pt(inner, 124), pt(cr, 124)
    a(f'<path class="sp-house" d="M{xi0:.1f} {yi0:.1f}L{xo0:.1f} {yo0:.1f}A{cr} {cr} 0 1 1 {xo1:.1f} {yo1:.1f}L{xi1:.1f} {yi1:.1f}"/>')
    a(f'<circle class="sp-turntable" cx="{cx}" cy="{mid:g}" r="{tr}"/>')
    a(f'<path class="sp-rail" d="M{cx - tr} {mid - 3:g}H{cx + tr}M{cx - tr} {mid + 3:g}H{cx + tr}"/>')
    a(f'<circle class="sp-pivot" cx="{cx}" cy="{mid:g}" r="4"/>')

    # labels
    ly = bottom + g["label"] + 4
    a(f'<text class="sp-label" x="{ax}" y="{ly}">backshop</text>')
    a(f'<text class="sp-label" x="{g["width"] - 2}" y="{ly}" text-anchor="end">roundhouse<tspan class="sp-pivot">.</tspan></text>')
    a("</svg>")
    return "\n".join(o)


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--engines", help="comma-separated engine names, default: the list in this file")
    ap.add_argument("path", nargs="?", default=pathlib.Path(__file__).parent.parent / "index.html")
    args = ap.parse_args()
    engines = args.engines.split(",") if args.engines else ENGINES
    page = pathlib.Path(args.path)
    html = page.read_text()
    svg = "\n".join(draw(engines, g) for g in (COMPACT, WIDE))
    svg = "\n".join("        " + line for line in svg.splitlines())
    block = f"<!-- siteplan:start -->\n{svg}\n        <!-- siteplan:end -->"
    html, n = re.subn(r"<!-- siteplan:start -->.*?<!-- siteplan:end -->", lambda _: block, html, flags=re.S)
    if n != 1:
        raise SystemExit(f"{page}: expected one siteplan:start / siteplan:end pair, found {n}")
    page.write_text(html)


if __name__ == "__main__":
    main()
