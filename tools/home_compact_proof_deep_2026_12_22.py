#!/usr/bin/env python3
"""Deep-verify compact-home proof v3 (Sheroz: "No verify again, deep").

v2 mock was WRONG measured against the original screenshot:
card-title white height 14->19px, width 48->66px; headline width
455->491px; Recent 21->26px; nav label 9->13px; gear centre
x595->608; black strip down the right edge. Text got BIGGER in
the mock while code shrinks it -- proof lied, design looked moved.

v3 builds AFTER only from exact crops of Sheroz's screenshot,
each scaled by the actual code ratio, anchored at the measured
original x (left edge / centre / right edge as the layout does):

  measured original (662x877): content x30..610, chip centre x76
  chip 50px, title x117, chevron centre x564, logo centre (52,58)
  wordmark left x83, Trial pill x403..560, gear centre (595,58)
  d54, cards y236 h83 pitch95, button y178..218, Recent head
  folder centre x42 text x65 SeeAll right x594, nav centres
  76/173/271/369/467/565, bar top y798, Home pill x27..124.

Code ratios applied: logo 29/32, wordmark 18.5/20, pill ~0.94,
gear 31/34, greeting 12/13, headline 22/24, button h 0.90,
chip 36/40, title 14/15, subtitle 11/12, chevron 19/20,
Recent 16.5/18, nav icon 19/21 label 10/10.5. Vertical only
compacts: card h83->74 pitch95->84, gaps shrink, nav bar
shorter anchored to bottom. Mock, not a device render.
"""
from PIL import Image, ImageDraw, ImageFont
import numpy as np

ORIG = "/home/hatch/workspace/user/files/1000269942_7_k9tg.jpg"
AFTER = "/home/hatch/workspace/editor-app/photo_proofs/home_compact_2026_12_22/after_mock.png"
PROOF = "/home/hatch/workspace/editor-app/photo_proofs/home_compact_2026_12_22/proof_grid.png"
W, H = 662, 877
L, R = 30, 610
orig = Image.open(ORIG).convert("RGB")
img = Image.new("RGB", (W, H), (10, 22, 30))
d = ImageDraw.Draw(img, "RGBA")
for y in range(H):  # full-width bg, no black strip
    t = y / H
    d.line([(0, y), (W, y)], fill=(int(13 + 2 * t), int(24 + 5 * t), int(33 + 5 * t)))

FB = "/usr/share/fonts/truetype/noto/NotoSans-Bold.ttf"
FS = "/usr/share/fonts/truetype/noto/NotoSans-SemiBold.ttf"
FR = "/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf"
def font(p, s): return ImageFont.truetype(p, s)

def scaled(box, sx, sy=None):
    c = orig.crop(box)
    return c.resize((max(1, round(c.width * sx)),
                     max(1, round(c.height * (sy or sx)))), Image.LANCZOS)

def keyed(box, sx, sy=None, thresh=45):
    c = scaled(box, sx, sy).convert("RGBA")
    a = np.array(c).astype(int)
    lum = a[:, :, :3].max(axis=2)
    a[:, :, 3] = np.clip((lum - thresh) * 6, 0, 255)
    return Image.fromarray(a.astype("uint8"))

def paste_left(c, x, cy):
    img.paste(c, (round(x), round(cy - c.height / 2)), c if c.mode == "RGBA" else None)
def paste_center(c, cx, cy):
    img.paste(c, (round(cx - c.width / 2), round(cy - c.height / 2)),
              c if c.mode == "RGBA" else None)
def paste_right(c, x, cy):
    img.paste(c, (round(x - c.width), round(cy - c.height / 2)),
              c if c.mode == "RGBA" else None)
def chip(box, cx, cy, size, radius):
    c = orig.crop(box).resize((size, size), Image.LANCZOS)
    m = Image.new("L", (size, size), 0)
    ImageDraw.Draw(m).rounded_rectangle((0, 0, size - 1, size - 1), radius=radius, fill=255)
    img.paste(c, (round(cx - size / 2), round(cy - size / 2)), m)
def hgrad(x0, y0, x1, y1, c0, c1, radius=0):
    g = Image.new("RGB", (x1 - x0, y1 - y0)); gd = ImageDraw.Draw(g)
    for i in range(x1 - x0):
        t = i / max(1, x1 - x0 - 1)
        gd.line([(i, 0), (i, y1 - y0)], fill=tuple(int(c0[k] + (c1[k] - c0[k]) * t) for k in range(3)))
    m = Image.new("L", g.size, 0)
    ImageDraw.Draw(m).rounded_rectangle((0, 0, g.width - 1, g.height - 1), radius=radius, fill=255)
    img.paste(g, (x0, y0), m)

# header: same centres/edges, code-ratio smaller
chip((28, 34, 76, 82), 52, 58, 44, 10)                       # logo 29/32
paste_left(keyed((80, 32, 198, 88), 18.5 / 20), 83, 58)      # wordmark
paste_right(scaled((403, 39, 560, 77), 0.94, 0.92), 560, 58)  # Trial pill, right edge fixed
chip((568, 31, 622, 85), 595, 58, 49, 24)                    # gear 31/34, centre fixed

# hero: same left x31/32, text smaller by code ratio
paste_left(keyed((31, 105, 165, 130), 12 / 13, thresh=28), 31, 102)     # greeting
paste_left(keyed((31, 130, 492, 162), 22 / 24), 31, 130)     # headline
btn = scaled((30, 178, 610, 218), 1.0, 0.90)                 # button full width, shorter
m = Image.new("L", btn.size, 0)
ImageDraw.Draw(m).rounded_rectangle((0, 0, btn.width - 1, btn.height - 1), radius=18, fill=255)
img.paste(btn, (L, 156), m)                                  # y156..192

# studio cards: x30..610, chip centre x76, title x117, chevron x564
cards = [(277, 258, 283), (372, 353, 378), (467, 449, 474),
         (562, 543, 568), (657, 638, 663)]  # orig chip cy, title top, subtitle top
top = 208
for cy0, ttop, stop in cards:
    cy = top + 37
    hgrad(L, top, R, top + 74, (15, 38, 48), (11, 29, 37), radius=16)
    d.rounded_rectangle((L, top, R, top + 74), radius=16, outline=(42, 82, 96), width=2)
    chip((51, cy0 - 25, 101, cy0 + 25), 76, cy, 45, 12)      # chip 36/40
    paste_left(keyed((117, ttop, 200, ttop + 20), 14 / 15), 117, cy - 13)
    paste_left(keyed((117, stop, 335, stop + 20), 11 / 12), 117, cy + 14)
    paste_center(keyed((552, cy0 - 16, 578, cy0 + 16), 19 / 20), 564, cy)
    top += 84
# cards end y=628

# Recent head: folder centre x42, text x65, See All right x594
paste_center(keyed((28, 746, 56, 774), 17 / 19), 42, 652)
paste_left(keyed((65, 748, 228, 773), 16.5 / 18), 65, 652)
paste_right(keyed((542, 750, 595, 772), 0.95), 594, 652)

# one recent card fits
hgrad(L, 674, R, 756, (15, 35, 45), (11, 27, 35), radius=16)
d.rounded_rectangle((L, 674, R, 756), radius=16, outline=(42, 82, 96), width=2)
hgrad(42, 684, 146, 746, (45, 125, 245), (25, 200, 190), radius=10)
d.polygon([(86, 700), (86, 730), (112, 715)], fill=(255, 255, 255))
d.text((160, 690), "Jungle edit", font=font(FS, 22), fill=(242, 246, 248))
d.text((160, 722), "22 Dec 2026 • Video", font=font(FR, 17), fill=(155, 172, 178))
d.ellipse((564 - 18, 715 - 18, 564 + 18, 715 + 18), outline=(90, 120, 135), width=2)
d.polygon([(558, 705), (558, 725), (574, 715)], fill=(255, 255, 255))
for dy in (-10, 0, 10):
    d.ellipse((586, 715 + dy - 2, 590, 715 + dy + 2), fill=(170, 185, 190))

# nav: bar shorter, anchored bottom; centres unchanged
hgrad(14, 805, R, H, (11, 36, 40), (9, 30, 36), radius=0)
d.line([(14, 805), (R, 805)], fill=(42, 82, 96), width=2)
hgrad(27, 812, 124, 870, (25, 110, 165), (20, 165, 160), radius=15)  # Home pill same x
for cx in (76, 173, 271, 369, 467, 565):
    paste_center(keyed((cx - 16, 811, cx + 16, 843), 19 / 21, thresh=85), cx, 832)
    paste_center(keyed((cx - 30, 845, cx + 30, 862), 10 / 10.5, thresh=85), cx, 855)

img.save(AFTER)

# side-by-side + guides at identical x in both panels
proof = Image.new("RGB", (W * 2 + 24, H + 54), (5, 5, 5))
pd = ImageDraw.Draw(proof, "RGBA")
pd.text((14, 12), "BEFORE (Sheroz screenshot)", font=font(FB, 26), fill=(255, 255, 255))
pd.text((W + 38, 12), "AFTER compact — same places, smaller", font=font(FB, 26), fill=(0, 220, 200))
proof.paste(orig, (0, 54)); proof.paste(img, (W + 24, 54))
for gx in (L, 76, 117, 564, R):
    for ox in (0, W + 24):
        for y in range(54, 54 + H, 14):
            pd.line([(ox + gx, y), (ox + gx, y + 7)], fill=(0, 220, 200, 100), width=1)
proof.save(PROOF)

# measured check: white-text bands must shrink, never grow
def bands(path):
    a = np.array(Image.open(path).convert("RGB")).astype(int)
    white = (a[:, :, 0] > 200) & (a[:, :, 1] > 200) & (a[:, :, 2] > 200)
    out, rows = [], np.where(white.any(axis=1))[0]
    groups = []
    for r in rows:
        if groups and r - groups[-1][-1] <= 3: groups[-1].append(r)
        else: groups.append([r])
    for g in groups:
        sub = white[g[0]:g[-1] + 1]
        if len(g) >= 4 and sub.sum() > 30:
            xs = np.where(sub.any(axis=0))[0]
            out.append((g[0], g[-1], int(xs.min()), int(xs.max())))
    return out
print("ORIG white bands:", bands(ORIG))
print("AFTER white bands:", bands(AFTER))
print("saved", AFTER, PROOF, proof.size)
