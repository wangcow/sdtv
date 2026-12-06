#!/usr/bin/env python3
"""Steam library artwork for sdtv: capsule, wide capsule, hero, logo, icon.

Writes an SVG and a PNG of each next to this script. Text is converted to
outlines, so the SVGs render the same without Montserrat installed.

Regenerating needs: ImageMagick with librsvg, Montserrat (OFL) ExtraBold and
SemiBold findable by fontconfig, and fontTools (`pip install fonttools`).
    python3 branding/steam/make_steam_art.py
"""
import random
import subprocess
from pathlib import Path

from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.ttLib import TTFont

OUT = Path(__file__).resolve().parent

BLUE, INDIGO = "#3D5AFE", "#1A237E"
NAVY0, NAVY1 = "#0B1030", "#05081A"
ACCENT = "#8C9EFF"


def _font(pattern):
    path = subprocess.run(["fc-match", "-f", "%{file}", pattern],
                          check=True, capture_output=True, text=True).stdout
    if "Montserrat" not in path:
        raise SystemExit(f"Montserrat not found (fc-match {pattern!r} gave {path!r})")
    return TTFont(path)


FONT_EXTRABOLD = _font("Montserrat:extrabold")
FONT_SEMIBOLD = _font("Montserrat:semibold")


def text_path(font, text, x, y, size, spacing, anchor, fill):
    """Text as one SVG <path>, baseline at y. No kerning; spacing is extra per gap."""
    gs = font.getGlyphSet()
    cmap = font.getBestCmap()
    hmtx = font["hmtx"]
    k = size / font["head"].unitsPerEm
    names = [cmap[ord(c)] for c in text]
    width = sum(hmtx[n][0] * k for n in names) + spacing * (len(names) - 1)
    pen_x = x - (width / 2 if anchor == "middle" else 0)
    parts = []
    for n in names:
        pen = SVGPathPen(gs)
        gs[n].draw(pen)
        d = pen.getCommands()
        if d:
            parts.append(f'<path transform="translate({pen_x:.2f},{y}) scale({k:.5f},{-k:.5f})" d="{d}"/>')
        pen_x += hmtx[n][0] * k + spacing
    return f'<g fill="{fill}">{"".join(parts)}</g>'

DEFS = f"""
<defs>
  <linearGradient id="tile" x1="0" y1="0" x2="0" y2="1">
    <stop offset="0" stop-color="{BLUE}"/><stop offset="1" stop-color="{INDIGO}"/>
  </linearGradient>
  <linearGradient id="screen" x1="0" y1="0" x2="1" y2="1">
    <stop offset="0" stop-color="#1B2236"/><stop offset="1" stop-color="#0D1220"/>
  </linearGradient>
  <linearGradient id="bg" x1="0" y1="0" x2="0" y2="1">
    <stop offset="0" stop-color="{NAVY0}"/><stop offset="1" stop-color="{NAVY1}"/>
  </linearGradient>
  <radialGradient id="glow" cx="0.5" cy="0.5" r="0.5">
    <stop offset="0" stop-color="{BLUE}" stop-opacity="0.55"/>
    <stop offset="1" stop-color="{BLUE}" stop-opacity="0"/>
  </radialGradient>
  <linearGradient id="fadeL" x1="0" y1="0" x2="1" y2="0">
    <stop offset="0" stop-color="{NAVY1}" stop-opacity="1"/>
    <stop offset="0.45" stop-color="{NAVY1}" stop-opacity="0.85"/>
    <stop offset="1" stop-color="{NAVY1}" stop-opacity="0"/>
  </linearGradient>
  <linearGradient id="fadeB" x1="0" y1="0" x2="0" y2="1">
    <stop offset="0" stop-color="{NAVY1}" stop-opacity="0"/>
    <stop offset="1" stop-color="{NAVY1}" stop-opacity="1"/>
  </linearGradient>
</defs>"""


def mark(x, y, size, tile=True):
    """The app icon (128-unit design) placed at x,y with the given size."""
    s = size / 128
    bg = f'<rect x="8" y="8" width="112" height="112" rx="26" fill="url(#tile)"/>' if tile else ""
    return f"""<g transform="translate({x},{y}) scale({s})">
  {bg}
  <rect x="20" y="28" width="82" height="56" rx="9" fill="#FFFFFF"/>
  <rect x="25" y="33" width="72" height="46" rx="5" fill="url(#screen)"/>
  <path d="M53 45 L71 56 L53 67 Z" fill="{ACCENT}"/>
  <rect x="45" y="88" width="32" height="5" rx="2.5" fill="#FFFFFF" opacity="0.85"/>
  <circle cx="96" cy="94" r="19" fill="#FFFFFF"/>
  <g fill="{INDIGO}">
    <rect x="91.5" y="82" width="9" height="24" rx="2.5"/>
    <rect x="84" y="89.5" width="24" height="9" rx="2.5"/>
  </g>
</g>"""


def guide(w, h, row_h, gap, seed, now_x=None, x0=0, y0=0, chan_w=None):
    """EPG-style guide: time ruler on top, channel column, then program blocks."""
    rnd = random.Random(seed)
    chan_w = chan_w if chan_w is not None else int(row_h * 1.6)
    rx = row_h * 0.16
    parts = []
    # time ruler
    ruler_h = row_h * 0.5
    slot = row_h * 1.5
    x = x0 + chan_w
    while x < w:
        parts.append(f'<rect x="{x:.0f}" y="{y0 + ruler_h * 0.35:.0f}" width="{max(2, row_h // 30)}" '
                     f'height="{ruler_h * 0.4:.0f}" fill="#FFFFFF" fill-opacity="0.18"/>')
        x += slot
    y = y0 + ruler_h
    while y < h:
        parts.append(f'<rect x="{x0}" y="{y:.0f}" width="{chan_w - gap:.0f}" height="{row_h - gap:.0f}" '
                     f'rx="{rx:.0f}" fill="#FFFFFF" fill-opacity="0.12"/>')
        parts.append(f'<rect x="{x0 + chan_w * 0.25:.0f}" y="{y + row_h * 0.25:.0f}" width="{chan_w * 0.5 - gap:.0f}" '
                     f'height="{row_h * 0.5 - gap:.0f}" rx="{rx * 0.6:.0f}" fill="#FFFFFF" fill-opacity="0.10"/>')
        x = x0 + chan_w
        first = True
        while x < w:
            cw = rnd.choice([2, 3, 3, 4, 6]) * slot / 2
            if first:
                cw = rnd.choice([1, 2, 3]) * slot / 2
                first = False
            op = rnd.choice([0.05, 0.07, 0.09])
            parts.append(f'<rect x="{x:.0f}" y="{y:.0f}" width="{cw - gap:.0f}" height="{row_h - gap:.0f}" '
                         f'rx="{rx:.0f}" fill="#FFFFFF" fill-opacity="{op}"/>')
            # title stub inside the block
            if cw > slot:
                parts.append(f'<rect x="{x + row_h * 0.25:.0f}" y="{y + row_h * 0.3:.0f}" width="{min(cw * 0.5, row_h * 2.4):.0f}" '
                             f'height="{row_h * 0.14:.0f}" rx="{row_h * 0.07:.0f}" fill="#FFFFFF" fill-opacity="0.10"/>')
            x += cw
        y += row_h
    if now_x is not None:
        parts.append(f'<rect x="{now_x}" y="{y0}" width="{max(2, row_h // 22)}" height="{h}" fill="{ACCENT}" opacity="0.7"/>')
    return "\n".join(parts)


def focused_cell(x, y, w, h, rx):
    """One highlighted program block, like focus in the guide."""
    return (f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{rx}" fill="{BLUE}" fill-opacity="0.85"/>'
            f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{rx}" fill="none" stroke="#FFFFFF" '
            f'stroke-opacity="0.9" stroke-width="{max(2, h // 18)}"/>')


def wordmark(x, y, size, anchor="start", color="#FFFFFF"):
    return text_path(FONT_EXTRABOLD, "sdtv", x, y, size, -size * 0.02, anchor, color)


def tagline(x, y, size, anchor="start", text="CONTROLLER-FIRST IPTV"):
    return text_path(FONT_SEMIBOLD, text, x, y, size, size * 0.18, anchor, ACCENT)


def svg(w, h, body, transparent=False):
    bg = "" if transparent else f'<rect width="{w}" height="{h}" fill="url(#bg)"/>'
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}">'
            f"{DEFS}{bg}{body}</svg>")


art = {}

# Capsule 600x900 (portrait library tile)
W, H = 600, 900
art["capsule_600x900"] = svg(W, H, f"""
{guide(W, H, 64, 8, seed=3, now_x=470)}
{focused_cell(300, 32 + 64 * 12, 250, 56, 10)}
<rect width="{W}" height="{H}" fill="url(#fadeB)" opacity="0.55"/>
<ellipse cx="300" cy="300" rx="300" ry="280" fill="url(#glow)"/>
{mark(150, 130, 300)}
{wordmark(300, 640, 150, "middle")}
{tagline(300, 700, 22, "middle")}
""")

# Wide capsule 920x430 (header / recent row)
W, H = 920, 430
art["wide_920x430"] = svg(W, H, f"""
{guide(W, H, 54, 7, seed=7, now_x=800, x0=560)}
{focused_cell(722, 27 + 54 * 6, 190, 47, 9)}
<rect width="{W}" height="{H}" fill="url(#fadeL)"/>
<ellipse cx="200" cy="215" rx="240" ry="220" fill="url(#glow)"/>
{mark(70, 85, 260)}
{wordmark(345, 255, 150)}
{tagline(352, 305, 21)}
""")

# Hero 3840x1240 (no text: Steam draws the logo over it, bottom-left)
W, H = 3840, 1240
art["hero_3840x1240"] = svg(W, H, f"""
{guide(W, H, 124, 14, seed=11, now_x=2620, x0=1500)}
{focused_cell(2328, 62 + 124 * 4, 558, 110, 20)}
{focused_cell(2328, 62 + 124 * 6, 372, 110, 20).replace('fill-opacity="0.85"', 'fill-opacity="0.35"').replace('stroke-opacity="0.9"', 'stroke-opacity="0"')}
<rect width="2200" height="{H}" fill="url(#fadeL)" opacity="0.9"/>
<ellipse cx="2700" cy="560" rx="1100" ry="700" fill="url(#glow)" opacity="0.8"/>
<rect width="{W}" height="{H}" fill="url(#fadeB)" opacity="0.6"/>
""")

# Logo, transparent (sits over the hero); drawn on 1280x720, then cropped
W, H = 1280, 720
art["logo"] = svg(W, H, f"""
{mark(40, 160, 400)}
{wordmark(470, 470, 300)}
""", transparent=True)

# Icon 256x256
art["icon_256"] = svg(256, 256, mark(0, 0, 256), transparent=True)

for name, doc in art.items():
    svg_file = OUT / f"{name}.svg"
    svg_file.write_text(doc)
    png_file = OUT / f"{name}.png"
    if name.startswith("logo"):
        # Crop to the artwork so Steam scales the logo up, not a padded box.
        trim = subprocess.run(["magick", "-background", "none", f"svg:{svg_file}", "-format", "%@", "info:"],
                              check=True, capture_output=True, text=True).stdout
        size, ox, oy = trim.split("+")
        w, h = size.split("x")
        doc = doc.replace('viewBox="0 0 1280 720"', f'viewBox="{ox} {oy} {w} {h}"', 1)
        doc = doc.replace('width="1280" height="720"', f'width="{w}" height="{h}"', 1)
        svg_file.write_text(doc)
    subprocess.run(["magick", "-background", "none", f"svg:{svg_file}", "-depth", "8", str(png_file)], check=True)
    print(png_file.relative_to(OUT.parent.parent))
