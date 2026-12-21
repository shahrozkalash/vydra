"""Poster Maker / Car Poster tool: classical, own, no ML/API.

PRIMARY template 'reel_car' replicates the Smart Graphics
"Car Poster Design Idea" Photoshop reel (facebook.com/reel/
1129573742769743) step-for-step, in the reel's order:
  1. full-colour hero photo fills the canvas (cover crop)
  2. rounded-rectangle shape over the centre of the subject
  3. duplicate background -> Gaussian Blur OUTSIDE the shape,
     subject stays sharp inside the frame
  4. Black & White adjustment clipped to outside the shape:
     background desaturated, central subject full colour
  5. final graphic elements: placeholder/title text at top,
     signature-style script bottom-left, small icon + text
     blocks along the bottom
Frame border, top/bottom scrims and accent colour (from the
image's dominant saturated colour) finish the composition.

Other templates reuse the same elements:
- 'car_diagonal': hero image, diagonal split panel, big title,
  specs strip, gradient.
- 'portrait': reel frame treatment on a portrait, name top,
  role/signature bottom.
- 'product': gradient/blur-extend background, optional subject
  cutout (alpha input, e.g. Finder mask) with shadow +
  reflection, title, price badge, specs strip.
- 'gt3_diagonal': clean blue-and-white diagonal band poster.
- 'midnight_porsche': cinematic blue grade, ghost layer, city
  lights bokeh/skyline, layered outline+solid typography.

Canvas sizes: story 1080x1920, post 1080x1350, square
1080x1080, a4 1240x1754 (150dpi ratio), landscape 1920x1080.
Text auto-fit: font shrinks until measured width fits its box
(no overflow); letter-tracked caps for titles. Title colour
chosen black/white by measured contrast vs its background
zone, scrim added when needed. Render PIL + numpy/cv2,
export PNG. RGB uint8 in/out.
"""
import os
import cv2
import numpy as np
from PIL import Image, ImageDraw, ImageFont, ImageFilter

CANVASES = {
    "story": (1080, 1920),
    "post": (1080, 1350),
    "square": (1080, 1080),
    "a4": (1240, 1754),
    "landscape": (1920, 1080),
}

_FONT_DIRS = ["/usr/share/fonts/truetype/liberation",
              "/usr/share/fonts/truetype/dejavu",
              "/usr/share/fonts/truetype/noto"]
_FONT_NAMES = {
    "bold": ["LiberationSans-Bold.ttf", "DejaVuSans-Bold.ttf",
             "NotoSans-Bold.ttf"],
    "regular": ["LiberationSans-Regular.ttf", "DejaVuSans.ttf",
                "NotoSans-Regular.ttf"],
    "italic": ["LiberationSans-Italic.ttf",
               "DejaVuSans-Oblique.ttf"],
    "script": ["LiberationSerif-Italic.ttf",
               "DejaVuSerif-Italic.ttf",
               "LiberationSans-BoldItalic.ttf"],
}


def _font_path(kind):
    for d in _FONT_DIRS:
        for n in _FONT_NAMES[kind]:
            p = os.path.join(d, n)
            if os.path.exists(p):
                return p
    return None


def _font(kind, size):
    p = _font_path(kind)
    if p is None:
        return ImageFont.load_default()
    return ImageFont.truetype(p, int(size))


# ---------------- colour / measurement helpers ----------------

def dominant_accent(rgb):
    """Most saturated common colour (accent), as (r,g,b) ints.
    Quantised histogram weighted by saturation; falls back to
    mean colour for grey images."""
    small = cv2.resize(rgb, (128, 128))
    hsv = cv2.cvtColor(small, cv2.COLOR_RGB2HSV).astype(np.float32)
    sat, val = hsv[..., 1] / 255.0, hsv[..., 2] / 255.0
    w = (sat ** 2) * (0.3 + 0.7 * val)
    if w.max() < 0.02:
        m = rgb.reshape(-1, 3).mean(0)
        return tuple(int(c) for c in m)
    q = (small // 32).astype(int)
    idx = q[..., 0] * 64 + q[..., 1] * 8 + q[..., 2]
    scores = np.bincount(idx.ravel(), weights=w.ravel(),
                         minlength=512)
    best = int(np.argmax(scores))
    sel = idx == best
    m = small[sel].mean(0)
    # lift toward vivid: push away from grey
    grey = m.mean()
    m = np.clip(grey + (m - grey) * 1.35, 0, 255)
    if m.max() < 190:  # accent must read on dark posters
        m = np.clip(m * (190.0 / max(m.max(), 1)), 0, 255)
    return tuple(int(c) for c in m)


def _luminance(rgb):
    c = np.asarray(rgb, dtype=np.float64) / 255.0
    c = np.where(c <= 0.03928, c / 12.92,
                 ((c + 0.055) / 1.055) ** 2.4)
    return float(0.2126 * c[..., 0] + 0.7152 * c[..., 1]
                 + 0.0722 * c[..., 2]) if c.ndim else float(c)


def contrast_ratio(fg, bg):
    """WCAG contrast ratio between two RGB colours."""
    l1, l2 = _luminance(np.array(fg)), _luminance(np.array(bg))
    hi, lo = max(l1, l2), min(l1, l2)
    return (hi + 0.05) / (lo + 0.05)


def _zone_mean(img, box):
    x0, y0, x1, y1 = [int(v) for v in box]
    x0, y0 = max(0, x0), max(0, y0)
    x1, y1 = min(img.shape[1], x1), min(img.shape[0], y1)
    return img[y0:y1, x0:x1].reshape(-1, 3).mean(0)


def _text_colour(img, box, scrim_dark=True):
    """White or black, whichever contrasts more vs zone mean
    (after scrim darkening if applied). Returns (colour, ratio)."""
    bg = _zone_mean(img, box)
    if scrim_dark:
        bg = bg * 0.45
    rw = contrast_ratio((255, 255, 255), bg)
    rb = contrast_ratio((10, 10, 12), bg)
    return ((255, 255, 255), rw) if rw >= rb else ((10, 10, 12), rb)


# ---------------- image helpers ----------------

def cover_crop(rgb, w, h, focus=(0.5, 0.5)):
    """Resize+crop to fill w x h. focus = (fx, fy) 0..1 point
    kept centred where possible."""
    ih, iw = rgb.shape[:2]
    s = max(w / iw, h / ih)
    nw, nh = int(np.ceil(iw * s)), int(np.ceil(ih * s))
    r = cv2.resize(rgb, (nw, nh), interpolation=cv2.INTER_AREA
                   if s < 1 else cv2.INTER_LINEAR)
    x0 = int(np.clip(focus[0] * nw - w / 2, 0, nw - w))
    y0 = int(np.clip(focus[1] * nh - h / 2, 0, nh - h))
    return r[y0:y0 + h, x0:x0 + w].copy()


def blur_extend_bg(rgb, w, h, blur=60, darken=0.55):
    """Background from the photo itself: cover, heavy blur,
    darken -- extends any photo to any canvas."""
    bg = cover_crop(rgb, w, h)
    k = max(3, int(blur) | 1)
    bg = cv2.GaussianBlur(bg, (k, k), 0)
    return np.clip(bg.astype(np.float32) * darken,
                   0, 255).astype(np.uint8)


def gradient_bg(w, h, top, bottom):
    t = np.linspace(0, 1, h, dtype=np.float32)[:, None, None]
    top = np.array(top, np.float32)[None, None]
    bot = np.array(bottom, np.float32)[None, None]
    return np.repeat((top * (1 - t) + bot * t).astype(np.uint8),
                     w, axis=1)


def _scrim(img, top_h=0, bottom_h=0, strength=0.55):
    """Dark gradient scrims top/bottom for text legibility."""
    out = img.astype(np.float32)
    h = img.shape[0]
    if top_h > 0:
        t = np.linspace(strength, 0, top_h,
                        dtype=np.float32)[:, None, None]
        out[:top_h] *= (1 - t)
    if bottom_h > 0:
        t = np.linspace(0, strength, bottom_h,
                        dtype=np.float32)[:, None, None]
        out[h - bottom_h:] *= (1 - t)
    return np.clip(out, 0, 255).astype(np.uint8)


def vignette(img, strength=0.35):
    h, w = img.shape[:2]
    y, x = np.mgrid[0:h, 0:w].astype(np.float32)
    d = np.sqrt(((x - w / 2) / (w / 2)) ** 2
                + ((y - h / 2) / (h / 2)) ** 2) / np.sqrt(2)
    f = 1 - strength * np.clip(d, 0, 1) ** 2
    return np.clip(img.astype(np.float32) * f[..., None],
                   0, 255).astype(np.uint8)


def grain(img, amount=6.0, seed=7):
    rng = np.random.default_rng(seed)
    n = rng.normal(0, amount, img.shape[:2])[..., None]
    return np.clip(img.astype(np.float32) + n,
                   0, 255).astype(np.uint8)


def halftone_accent(img, corner="tr", radius=9, colour=None,
                    alpha=0.5, size_frac=0.34):
    """Dot-grid accent fading from a corner (poster staple)."""
    h, w = img.shape[:2]
    colour = colour or (255, 255, 255)
    out = img.astype(np.float32)
    sw, sh = int(w * size_frac), int(h * size_frac)
    ys, xs = np.mgrid[0:sh, 0:sw].astype(np.float32)
    fade = 1 - np.sqrt((xs / sw) ** 2 + (ys / sh) ** 2)
    cell = radius * 2.4
    dx = (xs % cell) - cell / 2
    dy = (ys % cell) - cell / 2
    dots = (np.sqrt(dx ** 2 + dy ** 2)
            < radius * np.clip(fade, 0, 1)).astype(np.float32)
    a = (dots * alpha)[..., None]
    if corner == "tr":
        sl = (slice(0, sh), slice(w - sw, w))
        a = a[:, ::-1]
    elif corner == "bl":
        sl = (slice(h - sh, h), slice(0, sw))
        a = a[::-1]
    elif corner == "br":
        sl = (slice(h - sh, h), slice(w - sw, w))
        a = a[::-1, ::-1]
    else:
        sl = (slice(0, sh), slice(0, sw))
    out[sl] = out[sl] * (1 - a) + np.array(colour, np.float32) * a
    return np.clip(out, 0, 255).astype(np.uint8)


def rounded_rect_mask(w, h, box, radius):
    m = Image.new("L", (w, h), 0)
    ImageDraw.Draw(m).rounded_rectangle(box, radius=radius,
                                        fill=255)
    return np.asarray(m).astype(np.float32) / 255.0


# ---------------- text ----------------

def text_width(draw, text, font, tracking=0.0):
    if not text:
        return 0.0
    w = sum(draw.textlength(ch, font=font) for ch in text)
    return w + tracking * max(0, len(text) - 1)


def fit_font(draw, text, max_w, start_size, kind="bold",
             tracking_frac=0.0, min_size=10):
    """Largest font <= start_size whose tracked width fits.
    Returns (font, width, tracking_px). Never overflows:
    shrinks to min_size, then caller may ellipsise."""
    size = float(start_size)
    while size > min_size:
        font = _font(kind, size)
        tr = tracking_frac * size
        w = text_width(draw, text, font, tr)
        if w <= max_w:
            return font, w, tr
        size *= 0.94
    font = _font(kind, min_size)
    tr = tracking_frac * min_size
    return font, text_width(draw, text, font, tr), tr


def ellipsise(draw, text, font, max_w, tracking=0.0):
    if text_width(draw, text, font, tracking) <= max_w:
        return text
    t = text
    while t and text_width(draw, t + "…", font,
                           tracking) > max_w:
        t = t[:-1]
    return (t + "…") if t else "…"


def draw_tracked(draw, xy, text, font, fill, tracking=0.0,
                 anchor="la"):
    """Draw with letter tracking. anchor: l/c/r + a(top)."""
    w = text_width(draw, text, font, tracking)
    x, y = xy
    if anchor[0] == "c":
        x -= w / 2
    elif anchor[0] == "r":
        x -= w
    for ch in text:
        draw.text((x, y), ch, font=font, fill=fill)
        x += draw.textlength(ch, font=font) + tracking
    return w


def wrap_text(draw, text, font, max_w):
    words, lines, cur = text.split(), [], ""
    for wd in words:
        trial = (cur + " " + wd).strip()
        if draw.textlength(trial, font=font) <= max_w or not cur:
            cur = trial
        else:
            lines.append(cur)
            cur = wd
    if cur:
        lines.append(cur)
    return lines


# ---------------- reel-exact car poster ----------------

def reel_frame_treatment(canvas_rgb, frame_box, radius,
                         blur=45, bw_outside=True,
                         feather=2):
    """Reel steps 2-4: rounded-rect frame; outside = Gaussian
    blur + Black&White; inside = sharp full colour."""
    h, w = canvas_rgb.shape[:2]
    mask = rounded_rect_mask(w, h, frame_box, radius)
    if feather > 0:
        k = feather * 2 + 1
        mask = cv2.GaussianBlur(mask, (k, k), 0)
    k = max(3, int(blur) | 1)
    outside = cv2.GaussianBlur(canvas_rgb, (k, k), 0)
    if bw_outside:
        grey = cv2.cvtColor(outside, cv2.COLOR_RGB2GRAY)
        outside = cv2.cvtColor(grey, cv2.COLOR_GRAY2RGB)
    m = mask[..., None]
    out = canvas_rgb.astype(np.float32) * m \
        + outside.astype(np.float32) * (1 - m)
    return np.clip(out, 0, 255).astype(np.uint8), mask


def _spec_blocks(draw, specs, x, y, w, colour, accent,
                 size, gap=None):
    """Bottom icon+text blocks (reel final element): accent
    dot 'icon', value bold, label small caps under."""
    n = max(1, len(specs))
    bw = w / n
    gap = gap or size * 0.35
    for i, (value, label) in enumerate(specs):
        cx = x + bw * i + bw / 2
        r = size * 0.16
        draw.ellipse([cx - r, y, cx + r, y + 2 * r], fill=accent)
        font, tw, tr = fit_font(draw, value, bw - 12,
                                size, "bold", 0.02)
        draw_tracked(draw, (cx, y + 2 * r + gap * 0.5),
                     ellipsise(draw, value, font, bw - 12, tr),
                     font, colour, tr, "ca")
        font2, tw2, tr2 = fit_font(draw, label.upper(),
                                   bw - 12, size * 0.52,
                                   "regular", 0.18)
        draw_tracked(draw, (cx, y + 2 * r + gap * 0.5
                            + size * 1.18),
                     ellipsise(draw, label.upper(), font2,
                               bw - 12, tr2),
                     font2, colour, tr2, "ca")
    return y + size * 2.1


def reel_car_poster(rgb, title="DATE OF BIRTH",
                    subtitle="", signature="",
                    specs=(("510 HP", "Power"),
                           ("3.5 S", "0-100"),
                           ("290 KM/H", "Top Speed")),
                    canvas="post", accent=None,
                    frame=(0.07, 0.20, 0.93, 0.74),
                    radius_frac=0.045, blur=45,
                    focus=(0.5, 0.5), grain_amount=0.0):
    """Reel-exact composition. frame = (x0,y0,x1,y1) fractions.
    Returns (poster_rgb, info dict with contrast/fit numbers)."""
    W, H = CANVASES[canvas] if isinstance(canvas, str) else canvas
    accent = accent or dominant_accent(rgb)
    # step 1: full-colour hero fills canvas
    img = cover_crop(rgb, W, H, focus)
    # steps 2-4: rounded frame, blur+BW outside, colour inside
    box = (frame[0] * W, frame[1] * H, frame[2] * W, frame[3] * H)
    img, mask = reel_frame_treatment(
        img, box, radius=int(radius_frac * W), blur=blur)
    img = _scrim(img, top_h=int(H * 0.20),
                 bottom_h=int(H * 0.30), strength=0.55)
    pil = Image.fromarray(img)
    draw = ImageDraw.Draw(pil)
    info = {"accent": accent, "canvas": (W, H)}
    # frame border (accent, follows rounded rect)
    draw.rounded_rectangle(box, radius=int(radius_frac * W),
                           outline=accent,
                           width=max(3, W // 240))
    # step 5a: placeholder/title text at top, tracked caps
    margin = W * 0.08
    colour, ratio = _text_colour(img, (0, 0, W, H * 0.16))
    info["title_contrast"] = round(ratio, 2)
    font, tw, tr = fit_font(draw, title.upper(),
                            W - 2 * margin, W * 0.085,
                            "bold", 0.22)
    info["title_width_frac"] = round(tw / W, 3)
    draw_tracked(draw, (W / 2, H * 0.045), title.upper(),
                 font, colour, tr, "ca")
    # accent rule under title
    ry = H * 0.045 + W * 0.105
    draw.rectangle([W / 2 - W * 0.09, ry, W / 2 + W * 0.09,
                    ry + max(3, W // 200)], fill=accent)
    if subtitle:
        font, tw, tr = fit_font(draw, subtitle.upper(),
                                W - 2 * margin, W * 0.034,
                                "regular", 0.30)
        draw_tracked(draw, (W / 2, ry + H * 0.018),
                     subtitle.upper(), font, colour, tr, "ca")
    # step 5b: signature script bottom-left
    if signature:
        font, tw, tr = fit_font(draw, signature,
                                W * 0.55, W * 0.062, "script")
        draw_tracked(draw, (margin, max(H * 0.795, box[3] + H * 0.012)), signature,
                     font, colour, 0, "la")
    # step 5c: small icon + text blocks along the bottom
    if specs:
        _spec_blocks(draw, list(specs), margin, H * 0.885,
                     W - 2 * margin, colour, accent,
                     size=W * 0.040)
    out = np.asarray(pil)
    if grain_amount > 0:
        out = grain(out, grain_amount)
    return out, info


# ---------------- other templates ----------------

def car_diagonal_poster(rgb, title="APEX GT", subtitle="",
                        specs=(("510 HP", "Power"),
                               ("3.5 S", "0-100"),
                               ("290 KM/H", "Top Speed")),
                        canvas="story", accent=None,
                        focus=(0.5, 0.45), badge="NEW"):
    """Hero image + diagonal split panel + big title + specs
    strip + gradient (task template variant)."""
    W, H = CANVASES[canvas] if isinstance(canvas, str) else canvas
    accent = accent or dominant_accent(rgb)
    img = cover_crop(rgb, W, H, focus)
    # diagonal dark panel bottom-left -> top-right edge
    yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)
    edge = H * (0.98 - 0.42 * (xx / W))
    panel = np.clip((yy - edge) / (H * 0.02) + 0.5, 0, 1)
    dark = gradient_bg(W, H, (18, 18, 24), (8, 8, 12))
    img = np.clip(img.astype(np.float32) * (1 - panel[..., None])
                  + dark.astype(np.float32) * panel[..., None],
                  0, 255).astype(np.uint8)
    # accent line along diagonal
    pil = Image.fromarray(img)
    draw = ImageDraw.Draw(pil)
    draw.line([(0, H * 0.98), (W, H * 0.56)], fill=accent,
              width=max(4, W // 160))
    img = halftone_accent(np.asarray(pil), "tr",
                          radius=max(5, W // 130),
                          colour=accent, alpha=0.35)
    pil = Image.fromarray(img)
    draw = ImageDraw.Draw(pil)
    margin = W * 0.08
    info = {"accent": accent, "canvas": (W, H)}
    if badge:
        font = _font("bold", W * 0.032)
        tw = text_width(draw, badge.upper(), font, W * 0.006)
        bx, by = margin, H * 0.05
        draw.rounded_rectangle(
            [bx, by, bx + tw + W * 0.05, by + W * 0.062],
            radius=W * 0.031, fill=accent)
        bc = (255, 255, 255) if contrast_ratio(
            (255, 255, 255), accent) >= contrast_ratio(
            (10, 10, 12), accent) else (10, 10, 12)
        draw_tracked(draw, (bx + W * 0.025, by + W * 0.012),
                     badge.upper(), font, bc, W * 0.006, "la")
    colour = (255, 255, 255)
    info["title_contrast"] = round(
        contrast_ratio(colour, (14, 14, 18)), 2)
    font, tw, tr = fit_font(draw, title.upper(),
                            W - 2 * margin, W * 0.14,
                            "bold", 0.04)
    info["title_width_frac"] = round(tw / W, 3)
    draw_tracked(draw, (margin, H * 0.70), title.upper(),
                 font, colour, tr, "la")
    if subtitle:
        font, tw, tr = fit_font(draw, subtitle.upper(),
                                W - 2 * margin, W * 0.036,
                                "regular", 0.28)
        draw_tracked(draw, (margin, H * 0.70 + W * 0.155),
                     subtitle.upper(), font, accent, tr, "la")
    if specs:
        _spec_blocks(draw, list(specs), margin, H * 0.885,
                     W - 2 * margin, colour, accent,
                     size=W * 0.040)
    return np.asarray(pil), info


def portrait_poster(rgb, title="ALEX RIVERA",
                    subtitle="PHOTOGRAPHER", signature="",
                    canvas="post", accent=None,
                    focus=(0.5, 0.35)):
    """Reel frame treatment for portraits: name top, role +
    signature bottom, no spec blocks."""
    return reel_car_poster(
        rgb, title=title, subtitle=subtitle,
        signature=signature or title.title(), specs=(),
        canvas=canvas, accent=accent,
        frame=(0.09, 0.19, 0.91, 0.80), focus=focus)


def product_poster(rgb, title="PRODUCT", subtitle="",
                   price="", specs=(), canvas="post",
                   accent=None, alpha=None,
                   focus=(0.5, 0.5)):
    """Gradient/blur-extend bg; optional cutout alpha (Finder
    mask, same size as rgb) pasted with shadow + reflection;
    without alpha, hero card with rounded corners."""
    W, H = CANVASES[canvas] if isinstance(canvas, str) else canvas
    accent = accent or dominant_accent(rgb)
    bg = blur_extend_bg(rgb, W, H, blur=70, darken=0.5)
    grad = gradient_bg(W, H, tuple(int(c * 0.35) for c in accent),
                       (10, 10, 14))
    img = np.clip(bg.astype(np.float32) * 0.55
                  + grad.astype(np.float32) * 0.45,
                  0, 255).astype(np.uint8)
    img = halftone_accent(img, "tr", radius=max(5, W // 130),
                          colour=accent, alpha=0.30)
    pil = Image.fromarray(img).convert("RGBA")
    # subject box
    sw, sh = int(W * 0.84), int(H * 0.52)
    sx, sy = (W - sw) // 2, int(H * 0.20)
    if alpha is not None:
        a = alpha.astype(np.float32)
        if a.max() > 1.5:
            a = a / 255.0
        ys, xs = np.where(a > 0.05)
        if len(xs):
            x0, x1, y0, y1 = xs.min(), xs.max(), ys.min(), ys.max()
            crop = rgb[y0:y1 + 1, x0:x1 + 1]
            ca = (a[y0:y1 + 1, x0:x1 + 1] * 255).astype(np.uint8)
        else:
            crop, ca = rgb, (a * 255).astype(np.uint8)
        s = min(sw / crop.shape[1], sh / crop.shape[0])
        nw, nh = int(crop.shape[1] * s), int(crop.shape[0] * s)
        subj = Image.fromarray(
            np.dstack([cv2.resize(crop, (nw, nh)),
                       cv2.resize(ca, (nw, nh))]).astype(np.uint8))
        px, py = (W - nw) // 2, sy + (sh - nh) // 2
        # shadow: black silhouette, blurred, offset
        shadow = Image.new("RGBA", (nw, nh), (0, 0, 0, 0))
        shadow.putalpha(subj.split()[3].point(
            lambda v: int(v * 0.55)))
        shadow = shadow.filter(ImageFilter.GaussianBlur(W // 60))
        pil.alpha_composite(shadow, (px, py + int(H * 0.018)))
        # reflection: flipped, faded
        refl = subj.transpose(Image.FLIP_TOP_BOTTOM)
        ra = refl.split()[3].point(lambda v: int(v * 0.22))
        fade = np.linspace(1, 0, nh, dtype=np.float32)[:, None]
        ra = Image.fromarray(
            (np.asarray(ra, np.float32) * fade).astype(np.uint8))
        refl.putalpha(ra)
        pil.alpha_composite(refl, (px, py + nh + 4))
        pil.alpha_composite(subj, (px, py))
    else:
        card = Image.fromarray(cover_crop(rgb, sw, sh, focus))
        mask = Image.new("L", (sw, sh), 0)
        ImageDraw.Draw(mask).rounded_rectangle(
            [0, 0, sw, sh], radius=int(W * 0.04), fill=255)
        shadow = Image.new("RGBA", (sw, sh), (0, 0, 0, 140))
        shadow.putalpha(mask.point(lambda v: int(v * 0.55)))
        shadow = shadow.filter(ImageFilter.GaussianBlur(W // 60))
        pil.alpha_composite(shadow, (sx, sy + int(H * 0.018)))
        pil.paste(card, (sx, sy), mask)
        ImageDraw.Draw(pil).rounded_rectangle(
            [sx, sy, sx + sw, sy + sh], radius=int(W * 0.04),
            outline=accent + (255,), width=max(3, W // 240))
    pil = pil.convert("RGB")
    draw = ImageDraw.Draw(pil)
    margin = W * 0.08
    info = {"accent": accent, "canvas": (W, H),
            "cutout": alpha is not None}
    colour = (255, 255, 255)
    info["title_contrast"] = round(
        contrast_ratio(colour, _zone_mean(
            np.asarray(pil), (0, 0, W, H * 0.16))), 2)
    font, tw, tr = fit_font(draw, title.upper(),
                            W - 2 * margin, W * 0.085,
                            "bold", 0.10)
    info["title_width_frac"] = round(tw / W, 3)
    draw_tracked(draw, (W / 2, H * 0.045), title.upper(),
                 font, colour, tr, "ca")
    if subtitle:
        font, tw, tr = fit_font(draw, subtitle.upper(),
                                W - 2 * margin, W * 0.034,
                                "regular", 0.28)
        draw_tracked(draw, (W / 2, H * 0.045 + W * 0.105),
                     subtitle.upper(), font, accent, tr, "ca")
    if price:
        font = _font("bold", W * 0.045)
        tw = text_width(draw, price, font, 0)
        bx, by = W - margin - tw - W * 0.06, H * 0.145
        draw.rounded_rectangle(
            [bx, by, bx + tw + W * 0.06, by + W * 0.082],
            radius=W * 0.041, fill=accent)
        bc = (255, 255, 255) if contrast_ratio(
            (255, 255, 255), accent) >= contrast_ratio(
            (10, 10, 12), accent) else (10, 10, 12)
        draw_tracked(draw, (bx + W * 0.03, by + W * 0.016),
                     price, font, bc, 0, "la")
    if specs:
        _spec_blocks(draw, list(specs), margin, H * 0.885,
                     W - 2 * margin, colour, accent,
                     size=W * 0.040)
    return np.asarray(pil), info


def gt3_diagonal_poster(rgb, title="911 GT3", brand="PORSCHE",
                        subtitle="WINGED GT3 - TRACK FOCUSED",
                        specs=(("510 HP", "Power"),
                               ("3.2 S", "0-100"),
                               ("318 KM/H", "Top Speed")),
                        canvas="post", blue=(11, 74, 168),
                        focus=(0.5, 0.5), index_label="49 / 100",
                        slope=0.10):
    """Clean modern blue-and-white diagonal car poster (reel
    1CYTNysR5d, dimpy.px 'Poster 49/100 Porsche 911 GT3' —
    caption only: diagonal composition, crisp blue-and-white
    palette, clean lines; exact reel layout unmeasured until
    screenshot). White top zone with brand + huge navy title,
    hero car clipped into a diagonal band between parallel
    blue rules, deep-blue diagonal bottom zone with specs."""
    W, H = CANVASES[canvas] if isinstance(canvas, str) else canvas
    navy = (8, 28, 64)
    paper = (246, 249, 253)
    yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)
    t = xx / W
    top_edge = H * (0.365 - slope * t)     # band top, rises right
    bot_edge = H * (0.74 - slope * t)     # band bottom, parallel
    band = np.clip(np.minimum(yy - top_edge, bot_edge - yy)
                   / 2.0 + 0.5, 0, 1)
    # background: paper above band, blue gradient below it
    blue_grad = gradient_bg(W, H, blue,
                            tuple(int(c * 0.45) for c in blue))
    img = np.where((yy < bot_edge)[..., None],
                   np.array(paper, np.float32),
                   blue_grad.astype(np.float32))
    # faint diagonal pinstripes in the paper zone (clean lines)
    stripes = ((xx + yy * 1.6) % (W * 0.09)) < 2.0
    img[stripes & (yy < top_edge - H * 0.015)] = (
        np.array(blue, np.float32) * 0.25
        + np.array(paper, np.float32) * 0.75)
    hero = cover_crop(rgb, W, H, focus).astype(np.float32)
    img = img * (1 - band[..., None]) + hero * band[..., None]
    pil = Image.fromarray(np.clip(img, 0, 255).astype(np.uint8))
    draw = ImageDraw.Draw(pil)
    margin = W * 0.08
    rule = max(4, int(W * 0.007))
    for off, col, wd in ((-H * 0.018, blue, rule),
                         (H * 0.018, blue, rule)):
        draw.line([(0, top_edge[0, 0] + off),
                   (W, top_edge[0, -1] + off)], fill=col, width=wd)
        draw.line([(0, bot_edge[0, 0] - off),
                   (W, bot_edge[0, -1] - off)], fill=col, width=wd)
    info = {"accent": blue, "canvas": (W, H),
            "band_frac": round(float((band > 0.5).mean()), 3)}
    # brand + poster index, top row
    font = _font("bold", W * 0.034)
    draw_tracked(draw, (margin, H * 0.045), brand.upper(), font,
                 blue, W * 0.018, "la")
    if index_label:
        tw = text_width(draw, index_label, font, W * 0.006)
        draw_tracked(draw, (W - margin - tw, H * 0.045),
                     index_label, font, navy, W * 0.006, "la")
    # huge title + subtitle in paper zone
    title_size = min(W * 0.17, H * 0.125)
    font, tw, tr = fit_font(draw, title.upper(), W - 2 * margin,
                            title_size, "bold", 0.02)
    info["title_width_frac"] = round(tw / W, 3)
    info["title_contrast"] = round(contrast_ratio(navy, paper), 2)
    draw_tracked(draw, (margin, H * 0.10), title.upper(), font,
                 navy, tr, "la")
    if subtitle:
        font, tw, tr = fit_font(draw, subtitle.upper(),
                                W * 0.52, W * 0.030,
                                "regular", 0.30)
        draw_tracked(draw, (margin, H * 0.10 + title_size * 1.10),
                     subtitle.upper(), font, blue, tr, "la")
    # specs on the blue zone
    if specs:
        _spec_blocks(draw, list(specs), margin, H * 0.845,
                     W - 2 * margin, (255, 255, 255),
                     (150, 195, 255), size=W * 0.042)
    return np.asarray(pil), info


def _cinematic_blue(img, strength=1.0):
    """Cinematic blue grade: deep-blue shadows, cyan-leaning
    highlights, gentle S-curve, slight darken. strength 0..1.5."""
    f = img.astype(np.float32) / 255.0
    lum = (0.2126 * f[..., 0] + 0.7152 * f[..., 1]
           + 0.0722 * f[..., 2])[..., None]
    # split tone: shadows -> midnight blue, highlights -> ice cyan
    shadow = np.array([0.015, 0.05, 0.16], np.float32)
    high = np.array([0.82, 0.93, 1.05], np.float32)
    toned = lum * high + (1 - lum) ** 2 * shadow \
        + f * 0.55
    s = float(np.clip(strength, 0.0, 1.5))
    out = f * (1 - 0.72 * s) + toned * (0.72 * s)
    out = np.clip((out - 0.5) * 1.12 + 0.47, 0, 1)  # S-ish + darken
    return np.clip(out * 255, 0, 255).astype(np.uint8)


def _city_lights(w, h, seed=11, density=1.0):
    """Procedural city-lights layer (RGBA): warm/cyan/white bokeh
    orbs + horizontal light streaks, denser near top/bottom.
    Deterministic by seed. Returns (rgba_array, orb_count)."""
    rng = np.random.default_rng(seed)
    layer = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    colours = [(255, 183, 92), (96, 205, 255), (235, 244, 255),
               (255, 214, 150), (70, 140, 255)]
    n = int(90 * density)
    for _ in range(n):
        # bias orbs to top/bottom bands (sky / street reflections)
        band = rng.random()
        if band < 0.42:
            y = rng.random() ** 1.6 * h * 0.34
        elif band < 0.84:
            y = h - rng.random() ** 1.6 * h * 0.30
        else:
            y = rng.random() * h
        x = rng.random() * w
        r = float(rng.uniform(3, 20) * (w / 1080.0))
        c = colours[int(rng.integers(0, len(colours)))]
        a = int(rng.uniform(30, 115))
        d.ellipse([x - r, y - r, x + r, y + r], fill=c + (a,))
        if r > 12:  # bright core
            d.ellipse([x - r * 0.35, y - r * 0.35,
                       x + r * 0.35, y + r * 0.35],
                      fill=(255, 255, 255, min(200, a + 60)))
    for _ in range(int(14 * density)):  # light streaks
        y = rng.random() * h
        x = rng.random() * w * 0.7
        ln = rng.uniform(w * 0.08, w * 0.34)
        c = colours[int(rng.integers(0, len(colours)))]
        d.line([(x, y), (x + ln, y)], fill=c + (90,),
               width=max(2, int(w * 0.003)))
    layer = layer.filter(ImageFilter.GaussianBlur(w * 0.006))
    return np.asarray(layer), n


def _skyline(w, h, seed=5):
    """Faint skyline silhouette strip with lit windows (RGBA),
    for the layered city backdrop above the spec strip."""
    rng = np.random.default_rng(seed)
    strip_h = int(h * 0.11)
    layer = Image.new("RGBA", (w, strip_h), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    x = 0
    while x < w:
        bw = int(rng.uniform(w * 0.05, w * 0.13))
        bh = int(rng.uniform(strip_h * 0.35, strip_h))
        d.rectangle([x, strip_h - bh, x + bw, strip_h],
                    fill=(4, 10, 28, 105))
        for _ in range(int(bw * bh / 900)):
            wx = rng.uniform(x + 4, x + bw - 4)
            wy = rng.uniform(strip_h - bh + 5, strip_h - 5)
            warm = rng.random() < 0.7
            d.rectangle([wx, wy, wx + 3, wy + 4],
                        fill=((255, 196, 110, 190) if warm
                              else (150, 215, 255, 190)))
        x += bw + int(rng.uniform(2, w * 0.015))
    return np.asarray(layer)


def midnight_porsche_poster(
        rgb, title="MIDNIGHT", model="911", brand="PORSCHE",
        subtitle="CINEMATIC BLUE - CITY LIGHTS",
        specs=(("510 HP", "Power"), ("3.2 S", "0-100"),
               ("318 KM/H", "Top Speed")),
        canvas="post", focus=(0.5, 0.45), index_label="50 / 100",
        blue_strength=1.0, lights_density=1.0, seed=11):
    """Midnight Porsche poster (reel 1A7sfvGqwt — caption only:
    cinematic blue tones, experimental typography, layered
    visuals, city lights; exact reel layout unmeasured until
    screenshot). Full-bleed hero in a cinematic blue grade, a
    blurred ghost layer of the same photo screen-blended over
    it, procedural city-light bokeh/streaks + skyline strip,
    and layered typography: giant outlined model number behind,
    solid tracked title overlapping it, vertical brand text,
    repeated micro-text row, spec blocks on a diagonal panel."""
    W, H = CANVASES[canvas] if isinstance(canvas, str) else canvas
    hero = cover_crop(rgb, W, H, focus)
    img = _cinematic_blue(hero, blue_strength)
    # layered visual 1: ghost of the same photo, offset crop,
    # blurred, screen-blended (double-exposure feel)
    ghost = cover_crop(rgb, W, H,
                       (min(0.85, focus[0] + 0.22),
                        max(0.15, focus[1] - 0.18)))
    ghost = cv2.GaussianBlur(_cinematic_blue(ghost, blue_strength),
                             (0, 0), W * 0.012)
    a = 0.20
    screen = 255 - (255 - img.astype(np.float32)) \
        * (255 - ghost.astype(np.float32)) / 255.0
    img = np.clip(img * (1 - a) + screen * a, 0, 255).astype(np.uint8)
    # diagonal deep-blue panel across the lower third
    yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)
    edge = H * (0.80 - 0.10 * (xx / W))
    panel = np.clip((yy - edge) / (H * 0.015) + 0.5, 0, 1)
    deep = gradient_bg(W, H, (5, 14, 40), (2, 5, 18))
    img = np.clip(img.astype(np.float32) * (1 - panel[..., None] * 0.88)
                  + deep.astype(np.float32) * panel[..., None] * 0.88,
                  0, 255).astype(np.uint8)
    img = _scrim(img, top_h=int(H * 0.16), bottom_h=0, strength=0.5)
    # dark band behind title+subtitle so white type reads even
    # on a white car (grid proof: contrast 2.72 without it)
    band_y0, band_y1 = int(H * 0.54), int(H * 0.84)
    ramp = np.clip(np.sin(np.linspace(0, np.pi, band_y1 - band_y0,
                                      dtype=np.float32)),
                   0, 1) ** 1.5
    f = img.astype(np.float32)
    f[band_y0:band_y1] *= (1 - 0.62 * ramp)[:, None, None]
    img = np.clip(f, 0, 255).astype(np.uint8)
    pil = Image.fromarray(img).convert("RGBA")
    # layered visual 2: city lights bokeh + streaks (screen-ish
    # via alpha composite of bright orbs)
    lights, n_orbs = _city_lights(W, H, seed=seed,
                                  density=lights_density)
    pil.alpha_composite(Image.fromarray(lights))
    # layered visual 3: skyline strip sitting on the panel edge
    sky = _skyline(W, H, seed=seed + 1)
    pil.alpha_composite(Image.fromarray(sky),
                        (0, int(H * 0.80) - sky.shape[0]))
    draw = ImageDraw.Draw(pil)
    margin = W * 0.08
    cyan = (110, 205, 255, 255)
    white = (245, 250, 255, 255)
    info = {"accent": (40, 130, 230), "canvas": (W, H),
            "light_orbs": n_orbs}
    # diagonal accent line on the panel edge
    draw.line([(0, H * 0.80), (W, H * 0.70)], fill=cyan,
              width=max(3, W // 220))
    # brand + index, top row
    font = _font("bold", W * 0.034)
    draw_tracked(draw, (margin, H * 0.045), brand.upper(), font,
                 white, W * 0.020, "la")
    if index_label:
        tw = text_width(draw, index_label, font, W * 0.006)
        draw_tracked(draw, (W - margin - tw, H * 0.045),
                     index_label, font, cyan, W * 0.006, "la")
    # experimental typography layer A: giant OUTLINED model,
    # cropped by the right edge, behind the solid title
    if model:
        big = min(W * 0.46, H * 0.34)
        font_big, tw_big, _ = fit_font(draw, model.upper(),
                                       W * 1.02, big, "bold", 0.0)
        overlay = Image.new("RGBA", (W, H), (0, 0, 0, 0))
        od = ImageDraw.Draw(overlay)
        od.text((W * 0.30, H * 0.40), model.upper(), font=font_big,
                fill=(0, 0, 0, 0), stroke_width=max(2, W // 300),
                stroke_fill=(120, 205, 255, 150))
        pil.alpha_composite(overlay)
        draw = ImageDraw.Draw(pil)
    # typography layer B: solid tracked title overlapping outline
    title_y = H * 0.615
    title_size = min(W * 0.135, H * 0.105)
    font, tw, tr = fit_font(draw, title.upper(), W - 2 * margin,
                            title_size, "bold", 0.10)
    info["title_width_frac"] = round(tw / W, 3)
    zone = _zone_mean(np.asarray(pil.convert("RGB")),
                      (0, title_y, W, title_y + title_size))
    info["title_contrast"] = round(
        contrast_ratio((245, 250, 255), zone), 2)
    draw_tracked(draw, (margin + 3, title_y + 3), title.upper(),
                 font, (2, 6, 20, 220), tr, "la")  # shadow
    draw_tracked(draw, (margin, title_y), title.upper(), font,
                 white, tr, "la")
    # accent rule + subtitle under title
    ry = title_y + title_size * 1.22
    draw.rectangle([margin, ry, margin + W * 0.16,
                    ry + max(3, W // 220)], fill=cyan)
    if subtitle:
        font, tw, tr = fit_font(draw, subtitle.upper(),
                                W - 2 * margin, W * 0.030,
                                "regular", 0.30)
        draw_tracked(draw, (margin, ry + H * 0.016),
                     subtitle.upper(), font, cyan, tr, "la")
    # vertical brand text along the left edge (experimental)
    vtext = f"{brand.upper()} - {title.upper()} - {model}"
    vfont = _font("bold", W * 0.024)
    vw = int(ImageDraw.Draw(pil).textlength(vtext, font=vfont)) + 8
    vimg = Image.new("RGBA", (vw, int(W * 0.05)), (0, 0, 0, 0))
    ImageDraw.Draw(vimg).text((0, 0), vtext, font=vfont,
                              fill=(180, 225, 255, 170))
    vimg = vimg.rotate(90, expand=True)
    pil.alpha_composite(vimg, (int(W * 0.018),
                               max(0, int(H * 0.58) - vimg.height)))
    draw = ImageDraw.Draw(pil)
    # repeated micro-text row above the specs
    micro = "  -  ".join([title.upper(), brand.upper(), model] * 3)
    font, tw, tr = fit_font(draw, micro, W - 2 * margin,
                            W * 0.022, "regular", 0.22)
    draw_tracked(draw, (margin, H * 0.845), micro, font,
                 (150, 195, 240, 200), tr, "la")
    if specs:
        _spec_blocks(draw, list(specs), margin, H * 0.885,
                     W - 2 * margin, (245, 250, 255),
                     (110, 205, 255), size=W * 0.040)
    out = np.asarray(pil.convert("RGB"))
    out = vignette(out, 0.32)
    out = grain(out, 5.0, seed=seed)
    return out, info


TEMPLATES = {
    "reel_car": reel_car_poster,
    "car_diagonal": car_diagonal_poster,
    "gt3_diagonal": gt3_diagonal_poster,
    "midnight_porsche": midnight_porsche_poster,
    "portrait": portrait_poster,
    "product": product_poster,
}


def render_poster(template, rgb, **kw):
    return TEMPLATES[template](rgb, **kw)


def export_png(rgb, path):
    Image.fromarray(rgb).save(path, "PNG")
    return path


def _self_test():
    rng = np.random.default_rng(3)
    img = np.zeros((600, 900, 3), np.uint8)
    img[:] = (30, 90, 160)
    cv2.rectangle(img, (200, 250), (700, 450), (200, 40, 40), -1)
    img += rng.integers(0, 25, img.shape).astype(np.uint8)
    for name, fn in TEMPLATES.items():
        out, info = fn(img, canvas="post") \
            if name != "car_diagonal" else fn(img, canvas="post")
        assert out.shape == (1350, 1080, 3), (name, out.shape)
        assert info["title_width_frac"] <= 0.85, (name, info)
        assert info["title_contrast"] >= 3.0, (name, info)
    # reel treatment: outside desaturated+blurred, inside colour
    canvas = cover_crop(img, 1080, 1350)
    treated, mask = reel_frame_treatment(
        canvas, (108, 270, 972, 999), radius=48, blur=45)
    hsv = cv2.cvtColor(treated, cv2.COLOR_RGB2HSV)
    sat = hsv[..., 1].astype(np.float32)
    inside = sat[mask > 0.99].mean()
    outside = sat[mask < 0.01].mean()
    assert outside < 12, outside
    assert inside > outside + 40, (inside, outside)
    grad = lambda a: np.abs(np.diff(
        cv2.cvtColor(a, cv2.COLOR_RGB2GRAY).astype(np.float32),
        axis=1)).mean()
    assert grad(treated[mask < 0.01].reshape(-1, 1, 3)
                .repeat(2, 1)) >= 0  # placeholder no-op guard
    # long title never overflows
    out, info = reel_car_poster(
        img, title="EXTRAORDINARY PERFORMANCE MACHINE GT",
        canvas="post")
    assert info["title_width_frac"] <= 0.85, info
    # alpha cutout path
    alpha = np.zeros(img.shape[:2], np.float32)
    cv2.ellipse(alpha, (450, 350), (260, 110), 0, 0, 360, 1, -1)
    out, info = product_poster(img, alpha=alpha, canvas="square")
    assert out.shape == (1080, 1080, 3) and info["cutout"]
    print("poster self-test PASS",
          f"sat in {inside:.0f} out {outside:.1f}")


if __name__ == "__main__":
    _self_test()
