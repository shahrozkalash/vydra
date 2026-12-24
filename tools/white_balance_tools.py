"""White Balance Fix — Camera Raw trick (reel 1EAqYaUnET, Piximperfect).

Reel method: open Camera Raw, use White Balance eyedropper on a neutral
area (or Auto), then fine-tune Temperature / Tint sliders.
Vydra version, own implementation:
- auto_wb: shades-of-gray illuminant estimate (p=6) blended with
  gray-world, gains clamped, skin-protected.
- eyedropper_wb: tap a neutral pixel -> gains make it neutral.
- temp_tint: Temperature (-100..100, blue<->yellow) and Tint
  (-100..100, green<->magenta) sliders, Camera Raw style.
All gains applied in linear RGB; skin protection limits correction
where skin hue detected so faces don't go grey/green.
"""
import numpy as np

def _lin(img):  # uint8 HxWx3 -> linear float
    x = img.astype(np.float32) / 255.0
    return np.where(x <= 0.04045, x / 12.92, ((x + 0.055) / 1.055) ** 2.4)

def _srgb(lin):
    x = np.clip(lin, 0, 1)
    y = np.where(x <= 0.0031308, x * 12.92, 1.055 * x ** (1/2.4) - 0.055)
    return np.clip(y * 255 + 0.5, 0, 255).astype(np.uint8)

def _skin_mask(img):
    r, g, b = [img[..., i].astype(np.float32) for i in range(3)]
    mx, mn = img.max(2).astype(np.float32), img.min(2).astype(np.float32)
    return ((r > 95) & (g > 40) & (b > 20) & (r > g) & (r > b)
            & (mx - mn > 15) & (np.abs(r - g) > 15)).astype(np.float32)

def _apply(img, gains, strength=1.0, skin_protect=0.5):
    lin = _lin(img)
    g = 1.0 + (np.asarray(gains, np.float32) - 1.0) * strength
    if skin_protect > 0:
        sm = _skin_mask(img)[..., None]
        gmap = 1.0 + (g - 1.0) * (1.0 - skin_protect * sm)
        out = lin * gmap
    else:
        out = lin * g
    # preserve mean luminance
    lum0 = (lin @ [0.2126, 0.7152, 0.0722]).mean()
    lum1 = (np.clip(out, 0, 1) @ [0.2126, 0.7152, 0.0722]).mean()
    if lum1 > 1e-6:
        out *= float(np.clip(lum0 / lum1, 0.7, 1.4))
    return _srgb(out)

def estimate_illuminant(img):
    lin = _lin(img).reshape(-1, 3)
    # exclude clipped / near-black
    m = (lin.max(1) < 0.98) & (lin.max(1) > 0.02)
    x = lin[m] if m.sum() > 100 else lin
    sog = (np.mean(x ** 6, 0)) ** (1/6)          # shades of gray
    gw = x.mean(0)                                # gray world
    wp = np.percentile(x, 99.5, 0)                # white patch
    est = 0.55 * sog + 0.30 * gw + 0.15 * wp
    return est / max(est[1], 1e-6)

def auto_wb(img, strength=0.75, skin_protect=0.5):
    est = estimate_illuminant(img)
    gains = np.clip(1.0 / np.maximum(est, 1e-4), 0.45, 2.2)
    return _apply(img, gains, strength, skin_protect), gains

def _sample_neutral(img, xy, radius):
    """Median linear colour of the tapped patch. Rejects samples
    that cannot carry the illuminant (2026-12-25, measured from
    the three-tools upload): clipped highlights have lost their
    channel ratios, near-black is noise. The old eyedropper
    accepted both and tinted the whole picture from garbage."""
    x, y = int(xy[0]), int(xy[1]); h, w = img.shape[:2]
    x = min(max(x, 0), w - 1); y = min(max(y, 0), h - 1)
    patch = img[max(0, y - radius):min(h, y + radius + 1),
                max(0, x - radius):min(w, x + radius + 1)].reshape(-1, 3)
    # Per-pixel validity (2026-12-25 v2): a tap patch straddling a
    # white shirt edge or a shadow still carries the illuminant in
    # its unclipped pixels. The old median-then-reject threw the
    # whole tap away once >50% of the patch clipped; now clipped
    # and near-black pixels are excluded first and the median of
    # the rest is the sample. Reject only when too little valid
    # area remains to trust.
    pf = patch.astype(np.float32) / 255.0
    luma = pf @ [0.2126, 0.7152, 0.0722]
    valid = (pf.max(1) <= 0.985) & (luma > 0.04)
    if valid.mean() < 0.2:
        if pf.max() > 0.985 and (pf.max(1) > 0.985).mean() > 0.5:
            raise ValueError("Sample is clipped. Tap a grey or "
                             "off-white area that still has detail.")
        raise ValueError("Sample is too dark. Tap a brighter "
                         "neutral area.")
    sample = np.median(pf[valid], 0)
    return _lin((sample * 255).astype(np.uint8).reshape(1, 1, 3))[0, 0]

def eyedropper_wb(img, xy, radius=6, strength=1.0, skin_protect=0.15,
                  highlight_knee=0.94):
    """Tap a neutral area -> gains make it neutral. xy is one
    (x, y) tap or a list of taps to average. Diagonal gains kept:
    measured on known-cast ground truth they beat CAT16 cone
    adaptation (MAE 5.1/3.3/7.9 vs 8.2/5.7/15.6). Clipped whites
    are blended back to the original above highlight_knee so a
    white shirt stays white instead of taking the inverse cast.
    skin_protect defaults lower than auto (0.15 vs 0.5): the user
    tapped a neutral, so protection fighting the correction cost
    MAE; grid-searched 0.25/0.15/0.1/0.05/0 on 6 gate21 pictures
    x warm/cool/green/magenta casts, 0.15 lowest total
    (4.07->3.70 warm, 4.80->4.62 magenta, green +0.07)."""
    taps = [xy] if np.isscalar(xy[0]) else list(xy)
    neutral = np.mean([_sample_neutral(img, p, radius) for p in taps], 0)
    gains = np.clip(neutral[1] / np.maximum(neutral, 1e-4), 0.4, 2.5)
    out = _apply(img, gains, strength, skin_protect)
    low = img.min(2).astype(np.float32) / 255.0
    if low.max() > highlight_knee:
        t = np.clip((low - highlight_knee)
                    / max(0.99 - highlight_knee, 1e-4), 0, 1)
        t = (t * t * (3 - 2 * t))[..., None]
        out = np.clip(out * (1 - t) + img * t + 0.5, 0, 255).astype(np.uint8)
    return out, gains

def temp_tint(img, temperature=0, tint=0, strength=1.0, skin_protect=0.5):
    """Camera Raw sliders -100..100. Temp+ = warmer (more R, less B).
    Tint+ = magenta (less G), Tint- = green."""
    t, ti = temperature / 100.0, tint / 100.0
    gains = np.array([1 + 0.45*t, 1 - 0.28*ti, 1 - 0.45*t], np.float32)
    return _apply(img, gains, strength, skin_protect)

def cast_metric(img):
    """Mean chroma of near-neutral pixels; 0 = no cast."""
    x = img.astype(np.float32)
    mx, mn = x.max(2), x.min(2)
    neutral = (mx - mn < 45) & (mx > 60) & (mx < 245)
    if neutral.sum() < 50:
        neutral = np.ones(mx.shape, bool)
    d = x[neutral] - x[neutral].mean(1, keepdims=True)
    return float(np.sqrt((d ** 2).sum(1)).mean())
