# GT3 Diagonal Poster template — verification (2026-12-17)

Tool: `poster_tools.py::gt3_diagonal_poster`, registered in
`TEMPLATES` as `gt3_diagonal` (Design Space / Poster template).
Local proof only, **no push**. Other car pictures only
(Pexels stock cars in `~/workspace/tmp/poster_proof/stock/`).

## Reel source — caption only, screenshot pending

Reel `1CYTNysR5d` (dimpy.px, "Poster 49/100 Porsche 911 GT3"):
connector returned caption only, no transcript/steps/frames.
Caption facts used: clean modern aesthetic, diagonal
composition, crisp blue-and-white palette, track-focused GT3.
**Exact reel layout/fonts/positions are NOT measured — screenshot
requested from Sheroz and pending; re-match exact when it arrives.**
This build is the caption-faithful template, not a proven
exact-match.

## Template

White paper top zone (faint diagonal pinstripes, tracked brand
"PORSCHE" + poster index "49 / 100", huge navy title "911 GT3",
tracked subtitle), hero car clipped into a diagonal band
between parallel blue rules, deep-blue diagonal bottom zone
with 3 spec blocks. Editable: title, brand, subtitle, specs,
index label, blue shade, slope, focus, canvas
(post/story/square/a4/landscape).

## Measured (proof.py, 6 renders, grid inspected)

- Diagonal bottom edge rises **128 px** left→right on
  1080x1350 (slope 0.10), parallel band = 40% of canvas.
- Blue pixel fraction 0.34–0.66, white 0.26–0.33 across renders
  (blue-white palette dominant, car colour dependent).
- Title contrast navy-on-paper **15.9** (WCAG); title width
  0.62 of canvas, long title "911 GT3 RS WEISSACH" auto-fits
  ≤0.83, never overflows.
- Render 0.13–0.44 s post/square, 1.32 s story (VM CPU).
- Fixes from grid inspection: subtitle/rule collision and
  square-canvas title overlap fixed (title capped by height,
  subtitle width capped, band lowered) and re-proved.
- `poster_tools.py` self-test PASS with new template included.

## Limits (honest)

- Caption-only source: composition is inferred from caption
  words, not the reel frames. Screenshot pending.
- Stock proof cars are not a GT3; template is car-agnostic,
  user photo drops in via cover-crop + focus.
- No cutout: car stays inside diagonal band (Finder alpha
  variant possible later if reel shows cutout).

## Wiring estimate

Design Space template chip + text/spec/blue/slope fields +
hero focus drag, Flutter canvas render ~2–3 h (estimate),
parity vs Python numbers.
