#!/usr/bin/env python3
"""Compact-home proof v2: alignment exactly as original, only smaller/tighter.

Sheroz 2026-12-22: "Now it looks like they are moved from their place,
watch the design too." The previous mock shifted icon columns, put
double chips around card icons, overlapped gear/Trial pill and boxed
nav icons. This rebuild uses measured original geometry and keeps
every x position identical:

  content edges x=30..610, card chip centers x=76, titles x=115,
  chevrons x=558, header logo center x=52 / wordmark x=83 /
  Trial pill right edge x=556 / gear center x=600,
  Recent folder center x=42 / text x=65 / See All right x=593,
  nav centers x=75,173,271,369,467,565 (icons centered on labels).

Only sizes shrink (chip 52->44, logo 48->42, gear 54->46, nav icon
30->24) and vertical gaps/heights compact, so one Recent card fits.
Icons are exact crops from Sheroz's screenshot. Mock, not a device
render; app code mirrors this: smaller icons centered in their
original slots, original horizontal padding/title gap restored.
"""
from PIL import Image, ImageDraw, ImageFont

ORIG = "/home/hatch/workspace/user/files/1000269942_7_k9tg.jpg"
AFTER = "/home/hatch/workspace/editor-app/photo_proofs/home_compact_2026_12_22/after_mock.png"
PROOF = "/home/hatch/workspace/editor-app/photo_proofs/home_compact_2026_12_22/proof_grid.png"
W, H = 662, 877
L, R = 30, 610           # content edges, as original
CHIP_X, TITLE_X, CHEV_X = 76, 115, 558

orig = Image.open(ORIG).convert("RGB")
img = Image.new("RGB", (W, H), (5, 12, 16))
d = ImageDraw.Draw(img, "RGBA")

# background: subtle vertical gradient over content width, black strip right
for y in range(H):
    t = y / H
    d.line([(0, y), (626, y)], fill=(int(7 + 2 * t), int(17 + 9 * t), int(23 + 8 * t)))

FB = "/usr/share/fonts/truetype/noto/NotoSans-Bold.ttf"
FS = "/usr/share/fonts/truetype/noto/NotoSans-SemiBold.ttf"
FR = "/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf"
def font(p, s):
    return ImageFont.truetype(p, s)

def keyed_crop(box, size, thresh=60, red=False):
    """Crop from original, dark background keyed to transparent."""
    crop = orig.crop(box).resize(size, Image.LANCZOS).convert("RGBA")
    px = crop.load()
    for j in range(size[1]):
        for i in range(size[0]):
            r, g, b, _ = px[i, j]
            lum = r if red else max(r, g, b)
            a = max(0, min(255, int((lum - thresh) * 7)))
            px[i, j] = (r, g, b, a)
    return crop

def paste_center(crop, cx, cy):
    img.paste(crop, (int(cx - crop.width / 2), int(cy - crop.height / 2)), crop)

def paste_chip(box, cx, cy, size, radius):
    crop = orig.crop(box).resize((size, size), Image.LANCZOS)
    mask = Image.new("L", (size, size), 0)
    ImageDraw.Draw(mask).rounded_rectangle(
        (0, 0, size - 1, size - 1), radius=radius, fill=255)
    img.paste(crop, (int(cx - size / 2), int(cy - size / 2)), mask)

def hgrad(x0, y0, x1, y1, c0, c1, radius=0):
    grad = Image.new("RGB", (x1 - x0, y1 - y0))
    gd = ImageDraw.Draw(grad)
    for i in range(x1 - x0):
        t = i / max(1, x1 - x0 - 1)
        gd.line([(i, 0), (i, y1 - y0)],
                fill=tuple(int(c0[k] + (c1[k] - c0[k]) * t) for k in range(3)))
    mask = Image.new("L", grad.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle(
        (0, 0, grad.width - 1, grad.height - 1), radius=radius, fill=255)
    img.paste(grad, (x0, y0), mask)

# ---- header: same centers/edges, smaller art ----
paste_chip((28, 34, 76, 82), 52, 58, 42, 10)                    # logo
paste_center(keyed_crop((80, 32, 192, 88), (103, 52)), 83 + 51, 58)  # wordmark, left x=83
hgrad(404, 39, 556, 77, (12, 42, 58), (10, 58, 62), radius=19)
d.rounded_rectangle((404, 39, 556, 77), radius=19, outline=(70, 140, 220), width=2)
paste_center(keyed_crop((410, 50, 432, 72), (16, 16), thresh=95), 420, 58)
d.text((432, 58), "Trial \u00b7 15d left >", font=font(FS, 16),
       fill=(245, 248, 250), anchor="lm")  # right edge x=556, as original
d.ellipse((577, 35, 623, 81), fill=(16, 30, 38), outline=(52, 84, 96), width=2)
paste_center(keyed_crop((585, 45, 615, 75), (26, 26), thresh=80), 608, 58)  # gear, no overlap

# ---- hero: same left edge x=31 ----
d.text((31, 92), "Good afternoon", font=font(FR, 20), fill=(170, 185, 190))
d.text((31, 118), "Create something worth watching", font=font(FB, 29),
       fill=(245, 248, 250))
hgrad(L, 166, R, 204, (45, 125, 245), (25, 200, 190), radius=19)
d.text((320, 185), "+  New Project", font=font(FS, 24), fill=(255, 255, 255),
       anchor="mm")

# ---- studio cards: same edges/columns, height 80->74, gap 13->10 ----
cards = [
    ("Video", "Trim • Cut • Grade", 275),
    ("Photo", "Layers • Adjust • Mask", 368),
    ("Design", "Posters • Covers • Free canvas", 461),
    ("Audio", "Mix • Polish • Master", 554),
    ("AI Studio", "Your AI drives the edit", 647),
]
top = 222
for name, sub, orig_cy in cards:
    cy = top + 37
    hgrad(L, top, R, top + 74, (14, 36, 44), (10, 27, 34), radius=16)
    d.rounded_rectangle((L, top, R, top + 74), radius=16,
                        outline=(38, 74, 86), width=2)
    paste_chip((50, orig_cy - 26, 102, orig_cy + 26), CHIP_X, cy, 44, 12)
    d.text((TITLE_X, cy - 24), name, font=font(FS, 25), fill=(242, 246, 248))
    d.text((TITLE_X, cy + 8), sub, font=font(FR, 19), fill=(155, 172, 178))
    paste_center(keyed_crop((545, orig_cy - 14, 571, orig_cy + 14), (22, 24)),
                 CHEV_X, cy)
    top += 84
# cards end y=632

# ---- Recent Projects: same folder/text/See All x ----
paste_center(keyed_crop((28, 746, 56, 774), (24, 24)), 42, 658)
d.text((65, 658), "Recent Projects", font=font(FB, 26),
       fill=(242, 246, 248), anchor="lm")
d.text((593, 658), "See All", font=font(FR, 20), fill=(70, 145, 235),
       anchor="rm")

# one recent card now fits (same edges/columns)
hgrad(L, 680, R, 762, (14, 32, 42), (10, 25, 33), radius=16)
d.rounded_rectangle((L, 680, R, 762), radius=16, outline=(38, 74, 86), width=2)
hgrad(42, 690, 146, 752, (45, 125, 245), (25, 200, 190), radius=10)
d.polygon([(86, 706), (86, 736), (112, 721)], fill=(255, 255, 255))
d.text((160, 696), "Jungle edit", font=font(FS, 24), fill=(242, 246, 248))
d.text((160, 728), "22 Dec 2026 • Video", font=font(FR, 18),
       fill=(155, 172, 178))
d.ellipse((CHEV_X - 19, 721 - 19, CHEV_X + 19, 721 + 19),
          outline=(90, 120, 135), width=2)
d.polygon([(CHEV_X - 6, 711), (CHEV_X - 6, 731), (CHEV_X + 10, 721)],
          fill=(255, 255, 255))
for dy in (-10, 0, 10):
    d.ellipse((586, 721 + dy - 2, 590, 721 + dy + 2), fill=(170, 185, 190))

# ---- bottom nav: same bar, same centers, icons 30->24 centered on labels ----
hgrad(14, 792, R, H, (10, 34, 38), (8, 28, 34), radius=0)
d.line([(14, 792), (R, 792)], fill=(38, 74, 86), width=2)
hgrad(27, 800, 124, 870, (25, 110, 165), (20, 165, 160), radius=16)
nav = [("Home", 75), ("Video", 173), ("Photo", 271),
       ("Design", 369), ("Audio", 467), ("AI", 565)]
for label, cx in nav:
    paste_center(keyed_crop((cx - 15, 811, cx + 15, 841), (24, 24),
                                red=(label == "Home")), cx, 826)
    d.text((cx, 856), label, font=font(FS if label == "Home" else FR, 17),
           fill=(245, 248, 250) if label == "Home" else (170, 185, 190),
           anchor="mm")

img.save(AFTER)

# ---- side-by-side proof with alignment guides at identical x ----
proof = Image.new("RGB", (W * 2 + 24, H + 54), (5, 5, 5))
pd = ImageDraw.Draw(proof, "RGBA")
pd.text((14, 12), "BEFORE (Sheroz screenshot)", font=font(FB, 26),
        fill=(255, 255, 255))
pd.text((W + 38, 12), "AFTER compact — same places, smaller",
        font=font(FB, 26), fill=(0, 220, 200))
proof.paste(orig, (0, 54))
proof.paste(img, (W + 24, 54))
for gx in (L, CHIP_X, TITLE_X, R):
    for ox in (0, W + 24):
        for y in range(54, 54 + H, 14):
            pd.line([(ox + gx, y), (ox + gx, y + 7)],
                    fill=(0, 220, 200, 110), width=1)
proof.save(PROOF)
print("saved", AFTER, PROOF, proof.size)
