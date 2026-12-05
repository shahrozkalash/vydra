#!/usr/bin/env python3
"""SUPERSEDED (2026-12-05): the launcher icon is now Sheroz's
supplied aperture-V art — see make_icon_raster.py. This wordmark
generator is kept for reference only.

Generate the Vydra launcher-icon foreground: the word "Vydra" as BOLD
FILLED letterforms (Liberation Sans Bold outlines extracted with fontTools),
laid out in the 108x108 adaptive-icon viewport, ink occupying the middle
~60% width, filled with a vertical chrome gradient.

Outputs:
  - vydra_wordmark.svg          (standalone SVG, same geometry + gradient)
  - ../android/app/src/main/res/drawable/ic_launcher_foreground.xml
Also renders a PNG preview (PIL polygon fill of the same transformed
contours) when given --preview <path>, for eyeball verification.
"""
import sys
from fontTools.ttLib import TTFont
from fontTools.pens.boundsPen import BoundsPen
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
from fontTools.pens.basePen import BasePen

FONT_PATH = "/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf"
TEXT = "Vydra"
VIEW = 108.0
TARGET_INK_W = 0.60 * VIEW  # wordmark ink spans middle ~60% of the viewport

GRADIENT = [(0.0, "#EACC9C"), (0.5, "#C8AA7F"), (1.0, "#8E7553")]


def fmt(v):
    s = f"{v:.1f}"
    return s[:-2] if s.endswith(".0") else s


def main():
    font = TTFont(FONT_PATH)
    glyph_set = font.getGlyphSet()
    hmtx = font["hmtx"]
    cmap = font.getBestCmap()

    glyph_names = [cmap[ord(c)] for c in TEXT]
    advances = [hmtx[g][0] for g in glyph_names]
    total_advance = sum(advances)

    # Ink bounds of the whole word, glyphs laid out by advance.
    x = 0.0
    bounds = []
    for name, adv in zip(glyph_names, advances):
        pen = BoundsPen(glyph_set)
        glyph_set[name].draw(pen)
        if pen.bounds:
            xmin, ymin, xmax, ymax = pen.bounds
            bounds.append((xmin + x, ymin, xmax + x, ymax))
        x += adv
    ink_xmin = min(b[0] for b in bounds)
    ink_ymin = min(b[1] for b in bounds)
    ink_xmax = max(b[2] for b in bounds)
    ink_ymax = max(b[3] for b in bounds)
    ink_w = ink_xmax - ink_xmin
    ink_h = ink_ymax - ink_ymin

    s = TARGET_INK_W / ink_w
    # (x, y) -> (s*x + tx, -s*y + ty): flip y, center ink in the viewport.
    tx = (VIEW - TARGET_INK_W) / 2.0 - s * ink_xmin
    ty = (VIEW - s * ink_h) / 2.0 + s * ink_ymax
    ink_top_view = ty - s * ink_ymax
    ink_bottom_view = ty - s * ink_ymin

    print(f"font: Liberation Sans Bold, upem={font['head'].unitsPerEm}")
    print(f"advances {list(zip(TEXT, advances))} total={total_advance}")
    print(f"ink bounds font units: x {ink_xmin}..{ink_xmax} (w {ink_w}), "
          f"y {ink_ymin}..{ink_ymax} (h {ink_h})")
    print(f"scale={s:.5f}; viewport ink: x {fmt(tx + s * ink_xmin)}.."
          f"{fmt(tx + s * ink_xmax)}, y {fmt(ink_top_view)}..{fmt(ink_bottom_view)}")

    # Per-glyph SVG path data in viewport coordinates.
    # NOTE: fontTools TransformPen takes a PostScript-order tuple
    # (xx, xy, yx, yy, dx, dy) with x' = xx*x + yx*y + dx,
    # y' = xy*x + yy*y + dy — NOT the (a, b, tx, c, d, ty) order.
    import re

    def round_nums(path_str):
        return re.sub(r"-?\d+\.\d+|-?\d+",
                      lambda m: fmt(float(m.group())), path_str)

    paths = []
    x = 0.0
    for name, adv in zip(glyph_names, advances):
        svg_pen = SVGPathPen(glyph_set)
        tpen = TransformPen(svg_pen, (s, 0, 0, -s, tx + s * x, ty))
        glyph_set[name].draw(tpen)
        d = round_nums(svg_pen.getCommands())
        assert len(d) > 40, f"glyph {name} path suspiciously short"
        paths.append((name, d))
        print(f"glyph {name}: path {len(d)} chars")
        x += adv

    # --- standalone SVG ---
    stops = "\n      ".join(
        f'<stop offset="{o}" stop-color="{c}"/>' for o, c in GRADIENT)
    svg_paths = "\n    ".join(
        f'<path d="{d}" fill="url(#chrome)"/>' for _, d in paths)
    svg = f'''<svg xmlns="http://www.w3.org/2000/svg" width="108" height="108" viewBox="0 0 108 108">
  <defs>
    <linearGradient id="chrome" x1="0" y1="{fmt(ink_top_view)}" x2="0" y2="{fmt(ink_bottom_view)}" gradientUnits="userSpaceOnUse">
      {stops}
    </linearGradient>
  </defs>
  <rect width="108" height="108" fill="#0A0A0A"/>
  <g>
    {svg_paths}
  </g>
</svg>
'''
    with open("vydra_wordmark.svg", "w") as f:
        f.write(svg)

    # --- Android vector drawable ---
    items = "\n              ".join(
        f'<item android:offset="{o}" android:color="{c}"/>'
        for o, c in GRADIENT)
    grad = f'''<aapt:attr name="android:fillColor">
            <gradient
                android:type="linear"
                android:startX="54"
                android:startY="{fmt(ink_top_view)}"
                android:endX="54"
                android:endY="{fmt(ink_bottom_view)}">
              {items}
            </gradient>
        </aapt:attr>'''
    path_xml = "\n    ".join(
        f'<path android:pathData="{d}">\n        {grad}\n    </path>'
        for _, d in paths)
    xml = f'''<?xml version="1.0" encoding="utf-8"?>
<!-- Launcher foreground: the full "Vydra" wordmark as BOLD FILLED
     letterforms (Liberation Sans Bold outlines, extracted with fontTools
     by icon_source/make_icon.py) filled with a vertical chrome gradient
     (light #F5F5F7 at top to #7A7A80 at bottom) on the glossy black
     #0A0A0A background. Ink spans x {fmt(tx + s * ink_xmin)}-{fmt(tx + s * ink_xmax)},
     y {fmt(ink_top_view)}-{fmt(ink_bottom_view)} of the 108 viewport: inside the
     adaptive-icon safe zone. -->
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    xmlns:aapt="http://schemas.android.com/aapt"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="108"
    android:viewportHeight="108">
    {path_xml}
</vector>
'''
    out = "../android/app/src/main/res/drawable/ic_launcher_foreground.xml"
    with open(out, "w") as f:
        f.write(xml)
    print(f"wrote vydra_wordmark.svg and {out}")

    if "--preview" in sys.argv:
        render_preview(font, glyph_names, advances, s, tx, ty,
                       sys.argv[sys.argv.index("--preview") + 1])


class _RecordPen(BasePen):
    """Collect flattened polygons (viewport coords) for the PIL preview."""

    def __init__(self, glyph_set, transform):
        super().__init__(glyph_set)
        self.transform = transform
        self.polys = []
        self._cur = None

    def _t(self, pt):
        xx, xy, dx, yx, yy, dy = self.transform
        return (xx * pt[0] + xy * pt[1] + dx, yx * pt[0] + yy * pt[1] + dy)

    def _moveTo(self, pt):
        self._cur = [self._t(pt)]
        self.polys.append(self._cur)

    def _lineTo(self, pt):
        self._cur.append(self._t(pt))

    def _curveToOne(self, pt1, pt2, pt3):
        p0 = self._cur[-1]
        a, b, c = self._t(pt1), self._t(pt2), self._t(pt3)
        for i in range(1, 13):
            t = i / 12.0
            mt = 1 - t
            self._cur.append((
                mt**3 * p0[0] + 3 * mt * mt * t * a[0] + 3 * mt * t * t * b[0] + t**3 * c[0],
                mt**3 * p0[1] + 3 * mt * mt * t * a[1] + 3 * mt * t * t * b[1] + t**3 * c[1]))

    def _qCurveToOne(self, pt1, pt2):
        p0 = self._cur[-1]
        a, b = self._t(pt1), self._t(pt2)
        for i in range(1, 13):
            t = i / 12.0
            mt = 1 - t
            self._cur.append((
                mt * mt * p0[0] + 2 * mt * t * a[0] + t * t * b[0],
                mt * mt * p0[1] + 2 * mt * t * a[1] + t * t * b[1]))

    def _closePath(self):
        pass

    def _endPath(self):
        pass


def render_preview(font, glyph_names, advances, s, tx, ty, path):
    from PIL import Image, ImageDraw
    glyph_set = font.getGlyphSet()
    scale = 8  # render at 864x864
    img = Image.new("RGB", (864, 864), (10, 10, 10))
    draw = ImageDraw.Draw(img)
    x = 0.0
    for name, adv in zip(glyph_names, advances):
        pen = _RecordPen(glyph_set,
                         (s * scale, 0, (tx + s * x) * scale,
                          0, -s * scale, ty * scale))
        glyph_set[name].draw(pen)
        for poly in pen.polys:
            draw.polygon(poly, fill=(217, 217, 222))
        x += adv
    img.save(path)
    print(f"preview written to {path}")


if __name__ == "__main__":
    main()
