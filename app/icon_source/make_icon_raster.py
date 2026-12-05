#!/usr/bin/env python3
"""Build the Vydra launcher-icon resources from Sheroz's supplied
art (vydra_icon_source.jpg, 2026-12-05): a camera-aperture "V" in
brushed champagne gold + platinum on glossy black, composed as a
rounded-square icon with WHITE outside its corners.

Outputs (all under icon_source/):
  - vydra_icons.b64.txt — the shippable bundle. The repo's push
    path is text-only, so the PNG resources ride as base64 lines
    ("res/path<TAB>base64"); app/android/app/build.gradle.kts
    decodes them into generated mipmap/drawable resources at
    build time (task decodeVydraIcons). The cleaned master is
    included as a JPEG entry (MASTER) so the bundle is the icon's
    source of record even though the JPG itself cannot be pushed.
  - vydra_icon_512.png — the in-app asset source; its base64 is
    embedded in app/lib/icon_art.dart (splash emblem + Home logo).

Geometry:
  - MASTER: the art made full-bleed square — the white corner
    surround is filled with the art's own glossy black (row-wise
    nearest-colour fill + feathered blur), so no white can appear
    in any shipped icon.
  - LEGACY (mipmap-*/ic_launcher.png + ic_launcher_round.png):
    the full master at 48/72/96/144/192 px; the round variant is
    circle-masked with transparent corners.
  - ADAPTIVE foreground (mipmap-*/ic_launcher_foreground_img.png):
    the master centred at 70% of the 108-unit viewport, nudged
    1.5% down — the V's ink stays inside the strict safe circle
    (radius ~0.33 of viewport) at the tips and well inside
    squircle masks; the art's own black blends into the adaptive
    background colour (@color/ic_launcher_background).
"""
import base64
import io
import os

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, "vydra_icon_source.jpg")

DENSITIES = {  # name -> scale vs mdpi
    "mdpi": 1.0,
    "hdpi": 1.5,
    "xhdpi": 2.0,
    "xxhdpi": 3.0,
    "xxxhdpi": 4.0,
}


def surround_mask(img: Image.Image) -> np.ndarray:
    """Boolean mask of the light surround OUTSIDE the rounded
    square. The JPG's surround is light grey (~230), not pure
    white, and the V itself has bright platinum — brightness
    alone cannot separate them. Connectivity can: the surround
    touches the image borders; the V's bright metal is enclosed
    by dark outlines. Flood-fill the bright region from the
    borders on a downscale, then lift the mask back up, dilated
    to swallow the JPEG fringe, and intersect with bright."""
    from collections import deque

    small = img.resize((512, 512), Image.LANCZOS)
    sa = np.asarray(small).astype(np.int16)
    bright = sa.min(axis=2) > 90
    seen = np.zeros(bright.shape, dtype=bool)
    q: deque[tuple[int, int]] = deque()
    for x in range(512):
        for y in (0, 511):
            if bright[y, x] and not seen[y, x]:
                seen[y, x] = True
                q.append((y, x))
    for y in range(512):
        for x in (0, 511):
            if bright[y, x] and not seen[y, x]:
                seen[y, x] = True
                q.append((y, x))
    while q:
        y, x = q.popleft()
        for ny, nx in ((y - 1, x), (y + 1, x), (y, x - 1), (y, x + 1)):
            if 0 <= ny < 512 and 0 <= nx < 512 and bright[ny, nx] and not seen[ny, nx]:
                seen[ny, nx] = True
                q.append((ny, nx))
    mask_img = Image.fromarray((seen * 255).astype(np.uint8)).resize(
        img.size, Image.NEAREST
    )
    mask_img = mask_img.filter(ImageFilter.MaxFilter(41))
    lifted = np.asarray(mask_img) > 0
    a = np.asarray(img).astype(np.int16)
    return lifted & (a.min(axis=2) > 90)


def fill_corners(img: Image.Image) -> Image.Image:
    """Replace the surround outside the rounded square with the
    art's own black: per-row nearest non-surround colour, then a
    feathered blur confined to the filled region."""
    white = surround_mask(img)
    if not white.any():
        return img
    a = np.asarray(img).astype(np.int16)
    filled = a.copy()
    h, w = white.shape
    for y in range(h):
        row_white = white[y]
        if not row_white.any():
            continue
        xs = np.nonzero(~row_white)[0]
        if len(xs) == 0:
            filled[y, :] = (10, 10, 10)
            continue
        idx = np.searchsorted(xs, np.arange(w))
        left = xs[np.clip(idx - 1, 0, len(xs) - 1)]
        right = xs[np.clip(idx, 0, len(xs) - 1)]
        pick_left = (np.arange(w) - left) <= (right - np.arange(w))
        # Sample ~12 px DEEPER than the nearest art pixel —
        # deeper meaning AWAY from the masked pixel, into the
        # art: the square's edge itself is a bright rim light
        # that would otherwise wash the whole corner; just past
        # the rim the art is its glossy black. (Sampling on the
        # wrong side lands back in the fringe and greys the
        # corner — direction is sign(sample - x), per pixel.)
        nearest = np.where(pick_left, left, right)
        direction = np.sign(nearest - np.arange(w))
        deep = np.clip(nearest + 12 * direction, xs[0], xs[-1])
        filled[y, row_white] = a[y, deep[row_white]]
    out = Image.fromarray(filled.astype(np.uint8))
    blurred = out.filter(ImageFilter.GaussianBlur(6))
    mask = Image.fromarray((white * 255).astype(np.uint8)).filter(
        ImageFilter.GaussianBlur(3)
    )
    return Image.composite(blurred, img, mask)


def png_b64(img: Image.Image) -> str:
    buf = io.BytesIO()
    img.save(buf, format="PNG", optimize=True)
    return base64.b64encode(buf.getvalue()).decode("ascii")


def main() -> None:
    src = Image.open(SRC).convert("RGB")
    master = fill_corners(src)
    side = master.size[0]
    assert master.size == (side, side), master.size

    # Sample the adaptive background from the art's own black at
    # its four edge midpoints (where the scaled foreground art
    # meets the solid background in the adaptive icon).
    pts = [
        master.getpixel((int(side * 0.5), int(side * 0.04))),
        master.getpixel((int(side * 0.04), int(side * 0.5))),
        master.getpixel((int(side * 0.5), int(side * 0.96))),
        master.getpixel((int(side * 0.96), int(side * 0.5))),
    ]
    bg = tuple(sum(p[i] for p in pts) // 4 for i in range(3))
    print("sampled background:", "#%02X%02X%02X" % bg, "from", pts)

    entries: list[tuple[str, str]] = []

    # Master of record (JPEG — the bundle's provenance entry;
    # the Gradle decoder skips anything not under mipmap//drawable/).
    buf = io.BytesIO()
    master.save(buf, format="JPEG", quality=92)
    entries.append(
        ("MASTER_ICON_JPG", base64.b64encode(buf.getvalue()).decode("ascii"))
    )

    for name, scale in DENSITIES.items():
        legacy = int(48 * scale)
        im = master.resize((legacy, legacy), Image.LANCZOS)
        entries.append((f"mipmap-{name}/ic_launcher.png", png_b64(im)))
        # Round: circle mask, transparent outside.
        rnd = im.convert("RGBA")
        m = Image.new("L", (legacy, legacy), 0)
        ImageDraw.Draw(m).ellipse((0, 0, legacy, legacy), fill=255)
        rnd.putalpha(m)
        entries.append((f"mipmap-{name}/ic_launcher_round.png", png_b64(rnd)))
        # Adaptive foreground: 108-unit viewport, art at 70%,
        # nudged down 1.5% so the V's bottom tip keeps clearance.
        view = int(108 * scale)
        art_side = int(view * 0.70)
        art = master.resize((art_side, art_side), Image.LANCZOS).convert("RGBA")
        canvas = Image.new("RGBA", (view, view), (0, 0, 0, 0))
        canvas.alpha_composite(
            art, (int(view * 0.15), int(view * 0.165))
        )
        entries.append(
            (f"mipmap-{name}/ic_launcher_foreground_img.png", png_b64(canvas))
        )

    bundle_path = os.path.join(HERE, "vydra_icons.b64.txt")
    with open(bundle_path, "w") as f:
        for path, b64 in entries:
            f.write(f"{path}\t{b64}\n")
    total = os.path.getsize(bundle_path)
    print(f"wrote {bundle_path} ({total} bytes, {len(entries)} entries)")

    app512 = master.resize((448, 448), Image.LANCZOS)
    app512.save(os.path.join(HERE, "vydra_icon_512.png"), optimize=True)
    print("wrote vydra_icon_512.png")


if __name__ == "__main__":
    main()
