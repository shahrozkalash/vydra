#!/usr/bin/env python3
"""Sharpen (Amount/Radius/Detail/Masking) + radial chromatic
aberration correction for the Vydra toolbox.

Checked 2026-12-25 against an uploaded sharpen/CA suite on 6
gate21 other pictures + synthetic ground truth (see
VERIFICATION_sharpen_ca_2026_12_25.md). The upload's core beat
Vydra's old unsharp stage by a wide margin (blur-recovery PSNR
51.8 vs 48.4 at matched strength), so the engine was rebuilt as
Vydra's own with two measured improvements:

* Noise-adaptive detail threshold: the soft threshold grows with
  an Immerkaer noise estimate (x2), so Detail can stay useful on
  clean pictures without amplifying grain on noisy ones
  (noise-4 recovery +0.72 dB, clean -0.03 dB).
* CA estimation on a 720px-long-edge copy instead of full res
  (scale error ~5e-5, ~2x faster); correction itself is full res.

v2 (2026-12-25, measured on the same 6 gate21 pictures):
* Sharpen high-pass is now noise-adaptive hybrid: dual-band
  (full + 0.5x half-sigma band) on clean pictures, blending to
  3-iteration Richardson-Lucy as measured noise rises
  (sigma 1.5/255 -> 3.5/255). Blur-recovery PSNR vs v1:
  blur0.8 +0.24, blur1.2 +0.47, +noise4 +0.28, +noise8 +0.32,
  clean+noise4 +0.46 dB; only noise2 -0.04. RL alone lost
  clean (-0.88), dual alone lost noisy (-0.14); hybrid keeps
  both wins. GL video gets dual-band only (RL needs multi-pass;
  GL threshold is already clean-only).
* CA correction resamples Lanczos4 instead of cubic
  (synthetic fringe MAE 0.243 -> 0.227); Dart/Kotlin CPU twins
  moved bilinear -> Catmull-Rom cubic (0.326 -> ~0.24 class),
  GL stays hardware bilinear.
* Defringe target is green-anchored (r/b capped at g+0.02)
  instead of desaturate-to-luma: synthetic purple fringe MAE
  0.442 -> 0.414, clean harm 0.004 -> 0.003.
* Rejected measured: radial-weighted / fine-grid / Laplacian
  CA estimation (no scale-error gain, Laplacian much worse
  with CA present), chroma-median defringe target.

Radius is in pixels at a 1080px long edge, so preview and export
sharpen alike. Amount 0..2 (app slider 0..100 maps to 0..1.6, so
slider 50 = the proven 0.8), radius 0.5..3, detail 0..1 (low =
soft noise threshold + tight halo clamp; high = fine texture,
more halo allowance), masking 0..1 (edges only; skin/sky safe).

CA: estimate_ca finds the red/blue radial scale that best aligns
their gradients with green; apply_ca_correction resamples R/B by
that scale (cubic) and optionally mutes purple fringes on hard
edges. For video, estimate once per clip and pass scales to every
frame (per-frame estimation would flicker).
"""
from __future__ import annotations

from typing import Optional, Tuple

import cv2
import numpy as np

REF_LONG_EDGE = 1080.0
CA_LIMIT = 0.006


def _to_f32_rgb(arr: np.ndarray) -> np.ndarray:
    a = np.asarray(arr)
    if a.ndim == 2:
        a = a[..., None]
    a = np.repeat(a, 3, axis=2) if a.shape[2] == 1 else a[..., :3]
    if a.dtype == np.uint8:
        return a.astype(np.float32) / 255.0
    if a.dtype == np.uint16:
        return a.astype(np.float32) / 65535.0
    return np.clip(np.nan_to_num(a.astype(np.float32)), 0.0, 1.0)


def _luma(rgb: np.ndarray) -> np.ndarray:
    return 0.2126 * rgb[..., 0] + 0.7152 * rgb[..., 1] + 0.0722 * rgb[..., 2]


def _scale_for(h: int, w: int) -> float:
    return max(h, w) / REF_LONG_EDGE


def estimate_noise_sigma(y: np.ndarray) -> float:
    """Immerkaer Laplacian noise estimate on luma, in 0..1 units."""
    if min(y.shape) < 3:
        return 0.0
    k = np.array([[1, -2, 1], [-2, 4, -2], [1, -2, 1]], np.float32)
    r = cv2.filter2D(y, -1, k)[1:-1, 1:-1]
    return float(np.sqrt(np.pi / 2.0) * np.mean(np.abs(r)) / 6.0)


def apply_sharpen(image_rgb: np.ndarray, amount: float = 0.8,
                  radius: float = 1.0, detail: float = 0.25,
                  masking: float = 0.0) -> np.ndarray:
    """Luma-only sharpening: adds no colour fringes of its own."""
    img = _to_f32_rgb(image_rgb)
    if amount <= 0:
        return img
    scale = _scale_for(*img.shape[:2])
    sigma = max(float(np.clip(radius, 0.5, 3.0)) * scale, 0.3)
    detail = float(np.clip(detail, 0.0, 1.0))
    y = _luma(img)
    blur = cv2.GaussianBlur(y, (0, 0), sigma)
    noise = estimate_noise_sigma(y)
    # Noise-adaptive hybrid high-pass (v2): dual-band detail on
    # clean pictures, Richardson-Lucy deconvolution as measured
    # noise rises (RL recovers blurred detail without the
    # grain amplification dual-band causes on noisy frames).
    a = float(np.clip((noise - 1.5 / 255.0) / (2.0 / 255.0), 0.0, 1.0))
    hp = (y - blur) + 0.5 * (cv2.GaussianBlur(y, (0, 0), sigma * 0.5)
                             - blur)
    if a > 0.0:
        est = np.clip(y, 1e-4, 1.0)
        for _ in range(3):
            conv = cv2.GaussianBlur(est, (0, 0), sigma)
            est = est * cv2.GaussianBlur(
                y / np.maximum(conv, 1e-4), (0, 0), sigma)
        hp = (1.0 - a) * hp + a * (est - y)

    # Soft noise threshold, raised by the measured noise level so
    # grain is not sharpened along with the picture.
    t = 0.012 * (1.0 - detail) + 2.0 * noise
    t2 = t * t + 1e-12
    hp = hp * hp * hp / (hp * hp + t2)
    sharp = y + float(amount) * 1.5 * hp

    # Halo control: overshoot may not leave the neighbourhood's
    # own range by more than the Detail allowance.
    k = np.ones((2 * max(1, round(sigma)) + 1,) * 2, np.uint8)
    over = 0.08 * detail * detail
    sharp = np.clip(sharp, cv2.erode(y, k) - over, cv2.dilate(y, k) + over)
    delta = sharp - y

    if masking > 0:
        g = cv2.GaussianBlur(y, (0, 0), max(1.2 * scale, 0.6))
        edge = cv2.magnitude(cv2.Sobel(g, cv2.CV_32F, 1, 0),
                             cv2.Sobel(g, cv2.CV_32F, 0, 1))
        thr = 0.6 * float(np.clip(masking, 0.0, 1.0))
        delta = delta * np.clip((edge - 0.5 * thr) / max(thr, 1e-4), 0, 1)

    return np.clip(img + delta[..., None], 0, 1).astype(np.float32)


def _scale_channel(c: np.ndarray, s: float,
                   interp: int = cv2.INTER_LANCZOS4) -> np.ndarray:
    h, w = c.shape
    m = np.float32([[s, 0, (1 - s) * (w - 1) / 2],
                    [0, s, (1 - s) * (h - 1) / 2]])
    return cv2.warpAffine(c, m, (w, h), flags=interp,
                          borderMode=cv2.BORDER_REFLECT_101)


def _grad(c: np.ndarray) -> np.ndarray:
    return cv2.magnitude(cv2.Sobel(c, cv2.CV_32F, 1, 0),
                         cv2.Sobel(c, cv2.CV_32F, 0, 1))


def estimate_ca(image_rgb: np.ndarray,
                limit: float = CA_LIMIT) -> Tuple[float, float]:
    """Red/blue radial scales that best align their edges to green.

    Runs on a <=720px copy: measured scale error ~5e-5 (a tenth of
    a pixel at the frame edge) at about half the full-res cost.
    A clean picture estimates within ~3.5e-5 of 1.0, so applying
    the result to a CA-free frame is a near-exact no-op.
    """
    img = _to_f32_rgb(image_rgb)
    h, w = img.shape[:2]
    s = min(1.0, 720.0 / max(h, w))
    if s < 1.0:
        img = cv2.resize(img, (max(8, int(w * s)), max(8, int(h * s))),
                         interpolation=cv2.INTER_AREA)
        h, w = img.shape[:2]
    m = int(limit * max(h, w)) + 3
    if min(h, w) <= 2 * m + 2:
        return 1.0, 1.0
    green = _grad(img[..., 1])[m:-m, m:-m]
    green = green - green.mean()
    gn = np.linalg.norm(green)
    if gn < 1e-9:
        return 1.0, 1.0
    scales = np.linspace(1 - limit, 1 + limit, 25)
    result = []
    for ch in (0, 2):
        scores = []
        for sc in scales:
            g = _grad(_scale_channel(img[..., ch], sc,
                                     cv2.INTER_CUBIC))[m:-m, m:-m]
            g = g - g.mean()
            scores.append(float((g * green).sum()
                                / (np.linalg.norm(g) * gn + 1e-9)))
        i = int(np.argmax(scores))
        best = float(scales[i])
        if 0 < i < len(scales) - 1:  # parabolic sub-step refinement
            a, b, c = scores[i - 1:i + 2]
            denom = a - 2 * b + c
            if denom < -1e-12:
                best += 0.5 * (a - c) / denom * (scales[1] - scales[0])
        result.append(float(np.clip(best, 1 - limit, 1 + limit)))
    return result[0], result[1]


def apply_ca_correction(image_rgb: np.ndarray,
                        scales: Optional[Tuple[float, float]] = None,
                        defringe: float = 0.0) -> np.ndarray:
    """Radial CA correction; scales=None measures them first.

    defringe 0..1 also mutes purple fringes on hard luma edges
    (purple-gated, green-anchored target; clean pictures change
    by ~0.003 MAE at 1.0 vs ~0.25 for a plain chroma-median
    defringe).
    """
    img = _to_f32_rgb(image_rgb)
    red, blue = scales if scales is not None else estimate_ca(img)
    out = img.copy()
    if abs(red - 1.0) > 1e-9:
        out[..., 0] = _scale_channel(img[..., 0], red)
    if abs(blue - 1.0) > 1e-9:
        out[..., 2] = _scale_channel(img[..., 2], blue)
    out = np.clip(out, 0, 1)
    if defringe > 0:
        y = _luma(out)
        k = np.ones((2 * max(1, round(3 * _scale_for(*y.shape))) + 1,) * 2,
                    np.uint8)
        edge = np.clip((cv2.dilate(y, k) - cv2.erode(y, k) - 0.25) / 0.25,
                       0, 1)
        purple = np.clip((np.minimum(out[..., 0], out[..., 2])
                          - out[..., 1]) * 6, 0, 1)
        t = (float(np.clip(defringe, 0.0, 1.0)) * edge * purple)[..., None]
        target = out.copy()
        cap = out[..., 1] + 0.02
        target[..., 0] = np.minimum(out[..., 0], cap)
        target[..., 2] = np.minimum(out[..., 2], cap)
        out = out * (1 - t) + target * t
    return out.astype(np.float32)
