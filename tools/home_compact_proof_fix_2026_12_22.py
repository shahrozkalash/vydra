#!/usr/bin/env python3
"""Fix compact-home proof: exact icons from Sheroz screenshot, only smaller.

The first mock drew approximated icons (square/grid/blocks/single star),
which changed the design. This pastes exact icon-chip crops from the
original screenshot, scaled down, into the compact mock. App code was
already unchanged icon-wise (movie/image/dashboard_customize/music_note/
auto_awesome; nav home/movie/image/dashboard_customize/audiotrack/
auto_awesome) -- only sizes changed.
"""
from PIL import Image, ImageDraw, ImageFont

ORIG = "/home/hatch/workspace/user/files/1000269942_7_k9tg.jpg"
AFTER = "/home/hatch/workspace/editor-app/photo_proofs/home_compact_2026_12_22/after_mock.png"
PROOF = "/home/hatch/workspace/editor-app/photo_proofs/home_compact_2026_12_22/proof_grid.png"

orig = Image.open(ORIG).convert("RGB")
after = Image.open(AFTER).convert("RGB")
d = ImageDraw.Draw(after)


def paste_crop(box, cx, cy, size, erase=None, erase_fill=(10, 28, 34)):
    if erase:
        d.rounded_rectangle(erase, radius=10, fill=erase_fill)
    crop = orig.crop(box).resize((size, size), Image.LANCZOS)
    mask = Image.new("L", (size, size), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, size - 1, size - 1), radius=max(4, size // 4), fill=255)
    after.paste(crop, (int(cx - size / 2), int(cy - size / 2)), mask)


# Logo V chip: exact, smaller (36 vs 44-ish original render)
paste_crop((28, 34, 76, 82), 38, 42, 36, erase=(12, 16, 66, 68), erase_fill=(7, 17, 23))
# Gear: exact, smaller
paste_crop((575, 36, 625, 86), 632, 42, 40, erase=(612, 18, 658, 66), erase_fill=(7, 17, 23))
# Trial pill icon (was missing in mock)
paste_crop((410, 52, 432, 74), 424, 42, 16, erase=(372, 30, 408, 54), erase_fill=(7, 17, 23))

# Studio card icon chips: exact chips incl. icon, scaled 44 -> 38
cards = [
    ((50, 255, 102, 307), 256),  # Video movie_outlined
    ((50, 348, 102, 400), 338),  # Photo image_outlined
    ((50, 441, 102, 493), 419),  # Design dashboard_customize_outlined
    ((50, 534, 102, 586), 500),  # Audio music_note_outlined
    ((50, 627, 102, 679), 581),  # AI Studio auto_awesome
]
for box, cy in cards:
    paste_crop(box, 59, cy, 38, erase=(33, cy - 26, 86, cy + 26), erase_fill=(13, 34, 42))

# Recent Projects folder icon: exact, smaller
paste_crop((30, 748, 54, 772), 27, 665, 22, erase=(10, 652, 46, 678), erase_fill=(7, 17, 23))

# Bottom nav icons: exact, smaller (28 -> 22)
nav = [
    ((60, 811, 90, 841), 55),    # Home
    ((159, 811, 189, 841), 165), # Video
    ((255, 811, 285, 841), 275), # Photo
    ((353, 811, 383, 841), 385), # Design
    ((451, 811, 481, 841), 495), # Audio
    ((551, 811, 581, 841), 605), # AI
]
for i, (box, cx) in enumerate(nav):
    fill = (18, 100, 122) if i == 0 else (10, 30, 36)
    paste_crop(box, cx, 828, 22, erase=(cx - 26, 810, cx + 26, 846), erase_fill=fill)

# Redraw Trial pill cleanly (erase clipped its left edge)
d.rectangle((355, 15, 408, 70), fill=(15, 28, 38))
d.rounded_rectangle((406, 20, 602, 64), radius=22, fill=(10, 38, 48), outline=(70, 140, 220), width=2)
_icon = orig.crop((410, 52, 432, 74)).resize((16, 16), Image.LANCZOS)
after.paste(_icon, (416, 34))
try:
    _f = ImageFont.truetype("/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf", 18)
except Exception:
    _f = ImageFont.load_default()
d.text((436, 32), "Trial \u00b7 15d left >", font=_f, fill=(255, 255, 255))

after.save(AFTER)

# Rebuild side-by-side proof
W, H = orig.size
proof = Image.new("RGB", (W * 2 + 24, H + 54), (5, 5, 5))
pd = ImageDraw.Draw(proof)
try:
    font = ImageFont.truetype("/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf", 26)
except Exception:
    font = ImageFont.load_default()
pd.text((14, 12), "BEFORE (Sheroz screenshot)", font=font, fill=(255, 255, 255))
pd.text((W + 38, 12), "AFTER compact — same icons, smaller", font=font, fill=(0, 220, 200))
proof.paste(orig, (0, 54))
proof.paste(after, (W + 24, 54))
proof.save(PROOF)
print("saved", AFTER, PROOF, proof.size)
