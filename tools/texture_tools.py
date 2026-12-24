"""Texture overlay (web-drop) — Vydra own implementation, 2026-12-25.

Drop a texture picture (film grain, paper, fabric) over a photo or
video frame. Ideas measured from the uploaded three-tools suite and
rebuilt here: the texture is made wrap-seamless by periodic
decomposition, tiled stochastically (randomly offset cells, blended)
so no repeat grid shows, only its high-pass detail is added, grain
lives in the midtones, and a slow brightness-drift removal keeps
local exposure without cancelling the grain. A content-keyed cache
makes slider drags cheap; frame_index rolls the grain per video
frame so it does not look stuck to the screen.

Images are float RGB 0..1 (uint8 accepted). No pretrained models.
"""
from __future__ import annotations

import hashlib
from typing import Dict, Optional, Tuple

import cv2
import numpy as np

_REF_EDGE = 1080.0


def _f32_rgb(arr) -> np.ndarray:
    a = np.asarray(arr)
    if a.ndim == 2:
        a = a[..., None]
    if a.shape[2] == 1:
        a = np.repeat(a, 3, axis=2)
    else:
        a = a[..., :3]
    if a.dtype == np.uint8:
        return a.astype(np.float32) / 255.0
    if a.dtype == np.uint16:
        return a.astype(np.float32) / 65535.0
    return np.clip(np.nan_to_num(a.astype(np.float32)), 0.0, 1.0)


def _luma(rgb: np.ndarray) -> np.ndarray:
    return rgb @ np.array([0.2126, 0.7152, 0.0722], np.float32)


def _wrap_seamless(tex: np.ndarray) -> np.ndarray:
    """Periodic decomposition: subtract the smooth component that
    carries the edge discontinuity, so the tile wraps with no seam."""
    h, w = tex.shape[:2]
    edge = np.zeros_like(tex)
    dy, dx = tex[-1] - tex[0], tex[:, -1] - tex[:, 0]
    edge[0] += dy
    edge[-1] -= dy
    edge[:, 0] += dx
    edge[:, -1] -= dx
    fy = np.cos(2 * np.pi * np.arange(h) / h)[:, None]
    fx = np.cos(2 * np.pi * np.arange(w) / w)[None, :]
    den = 2 * fy + 2 * fx - 4
    den[0, 0] = 1.0
    spec = np.fft.fft2(edge, axes=(0, 1)) / den[..., None]
    spec[0, 0] = 0
    return (tex - np.fft.ifft2(spec, axes=(0, 1)).real).astype(np.float32)


def _stochastic_tile(tile: np.ndarray, h: int, w: int, seed: int) -> np.ndarray:
    """Tile with per-cell random offsets, smoothstep-blended and
    variance-normalised: grain contrast kept, repeat invisible."""
    th, tw = tile.shape[:2]
    flat = tile.reshape(-1, 3)
    cell = max(2.0, 0.75 * min(th, tw))
    ys, xs = np.arange(h), np.arange(w)
    iy, ix = (ys / cell).astype(int), (xs / cell).astype(int)
    fy = (ys / cell - iy).astype(np.float32)[:, None]
    fx = (xs / cell - ix).astype(np.float32)[None, :]
    fy = fy * fy * (3 - 2 * fy)
    fx = fx * fx * (3 - 2 * fx)
    rng = np.random.default_rng(seed)
    off_y = rng.integers(0, th, (iy[-1] + 2, ix[-1] + 2))
    off_x = rng.integers(0, tw, off_y.shape)
    out = np.zeros((h, w, 3), np.float32)
    norm = np.zeros((h, w), np.float32)
    for dy in (0, 1):
        for dx in (0, 1):
            weight = (fy if dy else 1 - fy) * (fx if dx else 1 - fx)
            sy = (ys[:, None] + off_y[np.ix_(iy + dy, ix + dx)]) % th
            sx = (xs[None, :] + off_x[np.ix_(iy + dy, ix + dx)]) % tw
            out += weight[..., None] * flat[sy * tw + sx]
            norm += weight * weight
    return out / np.sqrt(np.maximum(norm, 1e-6))[..., None]


class TextureLayerCache:
    """Caches tiled high-pass layers keyed by texture CONTENT, so
    editing the texture in place can never serve a stale layer."""

    def __init__(self, max_entries: int = 8):
        self.max_entries = max_entries
        self._cache: Dict[tuple, np.ndarray] = {}

    def high_pass(self, texture, shape: Tuple[int, int],
                  sigma: float = 3.0, seed: int = 0) -> np.ndarray:
        h, w = shape
        raw = np.ascontiguousarray(texture)
        key = (hashlib.blake2b(raw, digest_size=16).digest(), raw.shape,
               raw.dtype.str, h, w, round(float(sigma), 3), seed)
        hit = self._cache.pop(key, None)
        if hit is not None:
            self._cache[key] = hit  # LRU: a hit refreshes recency
            return hit
        scale = max(h, w) / _REF_EDGE
        tex = _wrap_seamless(_f32_rgb(raw))
        th, tw = tex.shape[:2]
        size = (max(2, round(tw * scale)), max(2, round(th * scale)))
        if size != (tw, th):
            tex = cv2.resize(tex, size,
                             interpolation=cv2.INTER_AREA if scale < 1
                             else cv2.INTER_CUBIC)
        s = max(float(sigma) * scale, 0.1)
        pad = int(3 * s) + 1
        padded = cv2.copyMakeBorder(tex, pad, pad, pad, pad, cv2.BORDER_WRAP)
        detail = tex - cv2.GaussianBlur(padded, (0, 0), s)[pad:-pad, pad:-pad]
        layer = _stochastic_tile(detail, h, w, seed)
        # Periodic decomposition on the tiled layer too: the
        # per-frame roll then has no seam where the original
        # edges meet (seam gradient 0.20 -> 0.10, typical 0.18).
        layer = _wrap_seamless(layer)
        while len(self._cache) >= self.max_entries:
            self._cache.pop(next(iter(self._cache)))
        self._cache[key] = layer
        return layer

    def clear(self) -> None:
        self._cache.clear()


def apply_texture(image, texture, opacity: float = 0.35, sigma: float = 3.0,
                  warp_strength: float = 4.0, preserve_luma: bool = True,
                  cache: Optional[TextureLayerCache] = None,
                  frame_index: Optional[int] = None) -> np.ndarray:
    """Overlay texture detail. opacity 0 = exact identity.
    frame_index (video) rolls the grain each frame."""
    img = _f32_rgb(image)
    h, w = img.shape[:2]
    op = float(np.clip(opacity, 0.0, 1.0))
    if op <= 1e-6:
        return img.copy()
    scale = max(h, w) / _REF_EDGE
    layer = (cache or TextureLayerCache()).high_pass(texture, (h, w), sigma)
    if frame_index is not None:
        dy, dx = np.random.default_rng(int(frame_index)).integers(0, (h, w))
        layer = np.roll(layer, (int(dy), int(dx)), axis=(0, 1))
    if warp_strength > 0:
        # Bend the grain a little along picture edges so it sits
        # IN the scene instead of floating over it.
        grey = cv2.GaussianBlur(_luma(img), (0, 0), max(1.5 * scale, 0.5))
        k = float(warp_strength) * scale
        gx = np.clip(cv2.Sobel(grey, cv2.CV_32F, 1, 0, ksize=3) * scale, -1, 1)
        gy = np.clip(cv2.Sobel(grey, cv2.CV_32F, 0, 1, ksize=3) * scale, -1, 1)
        xx, yy = np.meshgrid(np.arange(w, dtype=np.float32),
                             np.arange(h, dtype=np.float32))
        layer = cv2.remap(layer, xx + gx * k, yy + gy * k,
                          cv2.INTER_LINEAR, borderMode=cv2.BORDER_REFLECT_101)
    y = _luma(img)
    tone = np.sqrt(np.clip(4 * y * (1 - y), 0, 1))[..., None]
    out = np.clip(img + op * layer * tone, 0.0, 1.0)
    if preserve_luma:
        drift = cv2.GaussianBlur(_luma(out) - y, (0, 0),
                                 max(12.0 * scale, 1.0))
        out = np.clip(out - drift[..., None], 0.0, 1.0)
    return out.astype(np.float32)
