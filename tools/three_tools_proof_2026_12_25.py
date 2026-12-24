#!/usr/bin/env python3
"""Proof for the three-tools round (2026-12-25): texture overlay,
WB eyedropper, lens blur — adopted/upgraded vs the upload and vs
old Vydra, on gate21 other pictures + synthetic ground truth."""
import glob, json, os, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import cv2
import numpy as np
from texture_tools import TextureLayerCache, apply_texture
from lens_blur_tools import apply_lens_blur, depth_from_box
import white_balance_tools as wb

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..',
                   'photo_proofs', 'three_tools_2026_12_25')
os.makedirs(OUT, exist_ok=True)
paths = sorted(glob.glob(os.path.join(
    os.path.dirname(os.path.abspath(__file__)), '..', 'ai_models',
    'real_part_data', 'gate21', 'images', '*.jpg')))[:4]
imgs = []
for p in paths:
    im = cv2.cvtColor(cv2.imread(p), cv2.COLOR_BGR2RGB)
    imgs.append(cv2.resize(im, (360, int(360 * im.shape[0] / im.shape[1]))))
h = min(i.shape[0] for i in imgs)
imgs = [i[:h] for i in imgs]
nums = {}

def lin(x):
    x = x.astype(np.float32) / 255
    return np.where(x <= 0.04045, x / 12.92, ((x + 0.055) / 1.055) ** 2.4)

def srgb(x):
    x = np.clip(x, 0, 1)
    y = np.where(x <= 0.0031308, x * 12.92, 1.055 * x ** (1 / 2.4) - 0.055)
    return np.clip(y * 255 + 0.5, 0, 255).astype(np.uint8)

# WB ground truth (known cast + neutral patch)
wb_rows = {}
for name, gains in [('warm', (1.35, 1.0, 0.62)), ('cool', (0.70, 1.0, 1.30)),
                    ('green', (0.9, 1.25, 0.85))]:
    maes = []
    for im in imgs:
        cast = srgb(lin(im) * np.array(gains, np.float32))
        cast[5:35, 5:35] = srgb(np.array([0.18] * 3, np.float32)
                                 * np.array(gains, np.float32))
        ref = im.copy(); ref[5:35, 5:35] = srgb(np.full(3, 0.18, np.float32))
        out, _ = wb.eyedropper_wb(cast, (20, 20))
        maes.append(np.abs(out.astype(np.float32)
                           - ref.astype(np.float32))[40:].mean())
    wb_rows[name] = round(float(np.mean(maes)), 2)
nums['wb_eyedropper_mae'] = wb_rows
# rejection + highlight
im = np.full((120, 120, 3), (200, 170, 120), np.uint8)
im[:30] = 255
out, _ = wb.eyedropper_wb(im, (60, 60))
nums['wb_white_kept'] = out[10, 10].tolist()
nums['wb_neutral'] = out[60, 60].tolist()
for label, px in [('clipped', (255, 250, 240)), ('dark', (8, 6, 4))]:
    t = np.full((60, 60, 3), 128, np.uint8); t[20:40, 20:40] = px
    try:
        wb.eyedropper_wb(t, (30, 30)); nums[f'wb_{label}'] = 'accepted'
    except ValueError:
        nums[f'wb_{label}'] = 'rejected'

# Lens: bleed + bokeh + depth box
s = np.full((400, 400, 3), 0.2, np.float32); s[100:300, 100:300] = (1, 0.2, 0.2)
d = np.ones((400, 400), np.float32); d[100:300, 100:300] = 0
o = apply_lens_blur(s, d, focus_depth=0, max_radius=28)
nums['lens_bleed_2px'] = round(float(o[200, 302, 0]), 3)
s2 = np.full((400, 400, 3), 0.15, np.float32)
cv2.circle(s2, (300, 100), 4, (1, 1, 1), -1)
d2 = np.ones((400, 400), np.float32)
o2 = apply_lens_blur(s2, d2, focus_depth=0.0, max_radius=20)
nums['lens_bokeh_centre'] = round(float(o2[100, 300].mean()), 3)
nums['lens_bokeh_edge14'] = round(float(o2[100, 314].mean()), 3)

# Texture: repeat correlation + cache
rng = np.random.default_rng(3)
tex = np.repeat(rng.uniform(0, 1, (96, 96, 1)), 3, axis=2).astype(np.float32)
flat = np.full((540, 960, 3), 0.5, np.float32)
cache = TextureLayerCache()
t0 = time.time(); o1 = apply_texture(flat, tex, cache=cache); t1 = time.time() - t0
t0 = time.time(); apply_texture(flat, tex, cache=cache); t2 = time.time() - t0
g = o1[..., 0] - o1[..., 0].mean()
nums['texture_repeat_corr'] = round(
    float(np.corrcoef(g[:, :-96].ravel(), g[:, 96:].ravel())[0, 1]), 3)
nums['texture_grain_std'] = round(float(o1.std()), 4)
nums['texture_first_s'] = round(t1, 2)
nums['texture_cached_s'] = round(t2, 2)

# Proof grid on a real other picture
im = imgs[0]
hh, ww = im.shape[:2]
dep = depth_from_box(im, (int(ww * .25), int(hh * .08),
                          int(ww * .5), int(hh * .84)))
lens = (apply_lens_blur(im, dep, focus_depth=0.05, max_radius=16) * 255
        ).astype(np.uint8)
cast = srgb(lin(im) * np.array([1.35, 1.0, 0.62], np.float32))
cast[5:35, 5:35] = srgb(np.array([0.18] * 3, np.float32)
                         * np.array([1.35, 1.0, 0.62], np.float32))
fixed, _ = wb.eyedropper_wb(cast, (20, 20))
grain_tex = np.repeat(rng.uniform(0, 1, (128, 128, 1)), 3, axis=2).astype(np.float32)
textured = (apply_texture(im, grain_tex, opacity=0.55) * 255).astype(np.uint8)
tiles = [im, lens, cast, fixed, textured]
labels = ['original', 'lens blur (box depth)', 'warm cast',
          'wb eyedropper fix', 'texture overlay']
grid = np.hstack(tiles)
for i, label in enumerate(labels):
    cv2.putText(grid, label, (i * ww + 8, 24), cv2.FONT_HERSHEY_SIMPLEX,
                0.55, (255, 255, 0), 2, cv2.LINE_AA)
cv2.imwrite(os.path.join(OUT, 'proof_grid.png'),
            cv2.cvtColor(grid, cv2.COLOR_RGB2BGR))
print(json.dumps(nums, indent=1))
print('proof:', os.path.join(OUT, 'proof_grid.png'))
