"""Lens Blur — Vydra own implementation, 2026-12-25.

Depth-layered aperture blur: the picture is split into depth
layers, each blurred with a disc (or polygon) aperture kernel and
composited far-to-near premultiplied, so a sharp subject never
bleeds colour into the blurred background and bright points bloom
into bokeh discs instead of gaussian smears. Measured against the
uploaded three-tools suite (same maths family, rebuilt here) and
against Vydra's old gaussian mask composite: bleed equal to
normalized convolution, bokeh disc real where gaussian has none.

depth_from_box: drag a box around the subject -> depth map
(classical GrabCut + guided edge refinement, no pretrained model).
SubjectTracker carries that mask through video frames with optical
flow + GrabCut re-fit; start a new tracker after a cut.

Images float RGB 0..1 (uint8 accepted); depth 0=near, 1=far.
"""
from __future__ import annotations

from typing import Tuple

import cv2
import numpy as np

_REF_EDGE = 1080.0
_GRID = np.linspace(0.0, 1.0, 65536, dtype=np.float32)
_TO_LINEAR = np.where(_GRID <= 0.04045, _GRID / 12.92,
                      ((_GRID + 0.055) / 1.055) ** 2.4).astype(np.float32)
_TO_SRGB = np.where(_GRID <= 0.0031308, _GRID * 12.92,
                    1.055 * _GRID ** (1 / 2.4) - 0.055).astype(np.float32)


def _f32_rgb(arr) -> np.ndarray:
    a = np.asarray(arr)
    if a.ndim == 2:
        a = a[..., None]
    a = np.repeat(a, 3, axis=2) if a.shape[2] == 1 else a[..., :3]
    if a.dtype == np.uint8:
        return a.astype(np.float32) / 255.0
    if a.dtype == np.uint16:
        return a.astype(np.float32) / 65535.0
    return np.clip(np.nan_to_num(a.astype(np.float32)), 0.0, 1.0)


def _lut(x, table):
    return table.take((np.clip(x, 0.0, 1.0) * 65535.0 + 0.5).astype(np.uint16))


def _luma(rgb):
    return rgb @ np.array([0.2126, 0.7152, 0.0722], np.float32)


def _aperture_kernel(radius: float, blades: int = 0) -> np.ndarray:
    n = int(np.ceil(radius))
    y, x = np.mgrid[-n:n + 1, -n:n + 1].astype(np.float32)
    dist = np.hypot(x, y)
    if blades >= 3:
        sector = 2 * np.pi / blades
        ang = np.mod(np.arctan2(y, x), sector) - sector / 2
        dist = dist * np.cos(ang) / np.cos(sector / 2)
    k = np.clip(radius + 0.5 - dist, 0, 1).astype(np.float32)
    return k / k.sum()


def _defocus(layer: np.ndarray, radius: float, blades: int) -> np.ndarray:
    """Aperture-blur a premultiplied RGBA layer; big radii run at
    reduced resolution (the blur hides the downscale)."""
    h, w = layer.shape[:2]
    d = 1 if radius < 4 else 2 if radius < 10 else 4
    if d > 1:
        layer = cv2.resize(layer, (max(1, w // d), max(1, h // d)),
                           interpolation=cv2.INTER_AREA)
    layer = cv2.filter2D(layer, -1, _aperture_kernel(radius / d, blades),
                         borderType=cv2.BORDER_REPLICATE)
    if d > 1:
        layer = cv2.resize(layer, (w, h), interpolation=cv2.INTER_LINEAR)
    return np.clip(layer, 0, None, out=layer)


def apply_lens_blur(image, depth_map, focus_depth: float = 0.25,
                    max_radius: float = 14.0, highlight_boost: float = 0.65,
                    highlight_knee: float = 0.70,
                    blades: int = 0) -> np.ndarray:
    """Layered depth blur, far to near. max_radius is in pixels at
    a 1080px long edge and scales with the picture, so preview and
    export match. Focus zone stays sharp; whites stay white."""
    img = _f32_rgb(image)
    h, w = img.shape[:2]
    depth = np.nan_to_num(np.asarray(depth_map, np.float32), nan=1.0)
    if depth.shape != (h, w):
        depth = cv2.resize(depth, (w, h), interpolation=cv2.INTER_LINEAR)
    signed = np.clip((np.clip(depth, 0, 1) - float(focus_depth)) * 2, -1, 1)
    signed = np.sign(signed) * np.maximum(np.abs(signed) - 0.08, 0) / 0.92

    lin = _lut(img, _TO_LINEAR)
    spec = np.clip((_luma(lin) - highlight_knee)
                   / max(1 - highlight_knee, 1e-4), 0, 1)
    boosted = lin * (1 + 6 * float(highlight_boost) * spec * spec)[..., None]

    radius_full = float(max_radius) * max(h, w) / _REF_EDGE
    # Layer count scales with blur radius (2026-12-25 v2): 9 fixed
    # layers quantised the radius on smooth depth ramps (MAE 1.17
    # levels vs a 49-layer reference, bright-dot scene); 17 layers
    # cut that to 0.66 and 25 to 0.49, bleed unchanged (0.200).
    # Small radii keep 9 — the quantisation is sub-pixel there.
    n_levels = 9 if radius_full < 6 else 17 if radius_full < 20 else 25
    levels = np.linspace(-1, 1, n_levels, dtype=np.float32)
    step = float(levels[1] - levels[0])
    out = np.zeros((h, w, 4), np.float32)
    for level in levels[::-1]:
        mask = np.clip(1 - np.abs(signed - level) / step, 0, 1).astype(np.float32)
        if not mask.any():
            continue
        radius = abs(float(level)) * radius_full
        src = lin if radius < 0.5 else boosted
        layer = np.dstack([src[..., 0] * mask, src[..., 1] * mask,
                           src[..., 2] * mask, mask])
        if radius >= 0.5:
            layer = _defocus(layer, radius, blades)
        keep = 1 - np.minimum(layer[..., 3], 1)
        out *= keep[..., None]
        out += layer
    return _lut(out[..., :3] / np.maximum(out[..., 3:], 1e-5), _TO_SRGB)


def refine_mask(image, mask: np.ndarray) -> np.ndarray:
    """Guided filter: snap a rough mask to real picture edges."""
    img = _f32_rgb(image)
    guide, p = _luma(img), mask.astype(np.float32)
    k = 2 * max(2, round(8 * max(guide.shape) / _REF_EDGE)) + 1

    def box(x):
        return cv2.boxFilter(x, -1, (k, k))

    mi, mp = box(guide), box(p)
    a = (box(guide * p) - mi * mp) / (box(guide * guide) - mi * mi + 1e-3)
    q = box(a) * guide + box(mp - a * mi)
    return np.clip((q - 0.5) * 3 + 0.5, 0, 1).astype(np.float32)


def _small_u8(img: np.ndarray) -> np.ndarray:
    s = min(1.0, 640 / max(img.shape[:2]))
    return cv2.resize((img * 255 + 0.5).astype(np.uint8), None, fx=s, fy=s,
                      interpolation=cv2.INTER_AREA)


def _grabcut(small, mask, rect, iterations, mode):
    cv2.setRNGSeed(0)
    cv2.grabCut(cv2.cvtColor(small, cv2.COLOR_RGB2BGR), mask, rect,
                np.zeros((1, 65)), np.zeros((1, 65)), iterations, mode)
    return np.isin(mask, (cv2.GC_FGD, cv2.GC_PR_FGD)).astype(np.float32)


def depth_from_box(image, box: Tuple[int, int, int, int],
                   iterations: int = 5) -> np.ndarray:
    """box=(x,y,width,height) around the subject. Returns depth:
    0 subject, 1 background. Classical GrabCut + edge refinement:
    weak on hair and low contrast — the Finder boats replace this
    when they pass their gate."""
    img = _f32_rgb(image)
    h, w = img.shape[:2]
    small = _small_u8(img)
    s = small.shape[1] / w
    rect = tuple(max(1, int(round(v * s))) for v in box)
    subject = _grabcut(small, np.zeros(small.shape[:2], np.uint8),
                       rect, iterations, cv2.GC_INIT_WITH_RECT)
    if not subject.any():
        raise ValueError("No subject found. Draw the box tighter around it.")
    up = cv2.resize(subject, (w, h), interpolation=cv2.INTER_LINEAR)
    return 1.0 - refine_mask(img, up)


class SubjectTracker:
    """Video: box the subject once, update() each following frame.
    Optical flow carries the mask, GrabCut re-fits its edge."""

    def __init__(self, first_frame, box: Tuple[int, int, int, int]):
        img = _f32_rgb(first_frame)
        self.depth = depth_from_box(img, box)
        small = _small_u8(img)
        self._gray = cv2.cvtColor(small, cv2.COLOR_RGB2GRAY)
        self._mask = cv2.resize(1 - self.depth,
                                (small.shape[1], small.shape[0]))
        self._area = float((self._mask > 0.5).sum())
        self._flow = cv2.DISOpticalFlow_create(
            cv2.DISOPTICAL_FLOW_PRESET_MEDIUM)

    def update(self, frame) -> np.ndarray:
        img = _f32_rgb(frame)
        small = _small_u8(img)
        gray = cv2.cvtColor(small, cv2.COLOR_RGB2GRAY)
        flow = self._flow.calc(gray, self._gray, None)
        xx, yy = np.meshgrid(np.arange(gray.shape[1], dtype=np.float32),
                             np.arange(gray.shape[0], dtype=np.float32))
        moved = cv2.remap(self._mask, xx + flow[..., 0], yy + flow[..., 1],
                          cv2.INTER_LINEAR)
        hard = (moved > 0.5).astype(np.uint8)
        k = np.ones((9, 9), np.uint8)
        sure_fg, maybe = cv2.erode(hard, k), cv2.dilate(hard, k)
        seed = np.full(gray.shape, cv2.GC_BGD, np.uint8)
        seed[maybe > 0] = cv2.GC_PR_BGD
        seed[hard > 0] = cv2.GC_PR_FGD
        seed[sure_fg > 0] = cv2.GC_FGD
        if not sure_fg.any():
            raise ValueError("Subject lost. Box it again.")
        fit = _grabcut(small, seed, None, 2, cv2.GC_INIT_WITH_MASK)
        if not 0.3 * self._area < fit.sum() < 3 * self._area:
            raise ValueError("Subject lost. Box it again.")
        self._gray, self._mask = gray, fit
        h, w = img.shape[:2]
        self.depth = 1.0 - refine_mask(
            img, cv2.resize(fit, (w, h), interpolation=cv2.INTER_LINEAR))
        return self.depth
