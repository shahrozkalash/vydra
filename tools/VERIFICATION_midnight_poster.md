# Midnight Porsche Poster template — verification (2026-12-17)

Tool: `poster_tools.py::midnight_porsche_poster`, registered in
`TEMPLATES` as `midnight_porsche` (Design Space / Poster
template). Local proof only, **no push**. Other car pictures
only (Pexels stock cars in `~/workspace/tmp/poster_proof/stock/`).

## Reel source — caption only, screenshot pending

Reel `1A7sfvGqwt`: caption facts used — midnight Porsche poster,
cinematic blue tones, experimental typography, layered visuals,
city lights. **Exact reel layout/fonts/positions are NOT
measured — screenshot pending from Sheroz; re-match exact when
it arrives.** This build is the caption-faithful template, not
a proven exact-match.

## Template (layers, back to front)

1. Full-bleed hero car, cinematic blue grade (deep-blue shadows,
   ice-cyan highlights, S-curve, darken; `blue_strength` 0–1.5).
2. Ghost layer: same photo, offset crop, blurred, screen-blended
   at 0.20 (double-exposure layered visual).
3. Diagonal deep-blue panel lower third + cyan edge line.
4. Dark sine band behind title zone (white type reads on a
   white car).
5. City lights: procedural warm/cyan/white bokeh orbs (seeded,
   denser top/bottom) + horizontal light streaks; skyline
   silhouette strip with lit windows on the panel edge.
6. Experimental typography: giant outlined model number ("911")
   cropped by the right edge behind a solid tracked title
   ("MIDNIGHT", shadowed), accent rule + tracked cyan subtitle,
   vertical brand text on the left edge, repeated micro-text
   row, brand + poster index top row, 3 spec blocks bottom.
7. Vignette + grain finish.

Editable: title, model, brand, subtitle, specs, index label,
blue strength, lights density, seed, focus, canvas
(post/story/square/a4/landscape).

## Measured (proof.py, 6 renders, grid inspected)

- Title contrast white-on-zone **8.43–19.26** (WCAG) after the
  dark band fix; first grid pass measured **2.72** on the white
  car (title unreadable) → band + shadow added → 8.43, re-proved.
- Title width 0.59–0.82 of canvas; long title "MIDNIGHT RUN"
  auto-fits 0.817, never overflows.
- Blue dominance (mean B−R): +17 to +49 on blue/dark cars,
  +3.4 on the red sunset car (grade fights a warm photo —
  honest limit, raise `blue_strength` there).
- Dark fraction (lum<80) 0.49–0.90 — midnight mood holds.
- City lights: 54–135 bokeh orbs by density; warm-light pixel
  fraction 0.0006–0.0029, cyan 0.009–0.138.
- Render 0.61–1.63 s (VM CPU). `poster_tools.py` self-test PASS
  with new template included.
- Fixes from grid inspection: title contrast band, bokeh
  alpha/size reduced (looked like rain on bright cars), skyline
  alpha 165→105 (subtitle collision), vertical text clipping,
  NaN at scrim ramp endpoint.

## Limits (honest)

- Caption-only source: composition inferred from caption words,
  not reel frames. Screenshot pending.
- Stock proof cars are not Porsches; template is car-agnostic,
  user photo drops in via cover-crop + focus.
- City lights/skyline are procedural, not a photographed city;
  on bright daylight photos the bokeh reads as light spots —
  best on dark/night hero photos (soft render proves it).

## Wiring estimate

Design Space template chip + text/spec/blue/lights fields +
hero focus drag, Flutter canvas render ~2–3 h (estimate),
parity vs Python numbers.
