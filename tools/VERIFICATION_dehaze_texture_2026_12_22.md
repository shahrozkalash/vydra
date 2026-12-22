# Dehaze + Texture + Effects tabs — 2026-12-22 (local, not pushed)

Reference: Sheroz screenshots 2026-12-22 12:21 PKT (Effects /
Vignette / Grain / Glow tabs; Texture/Clarity/Dehaze signed;
hollow-ring thumb; thin track). Own implementation, no copied
branding/assets.

## Wired
- GradeSettings: texture/dehaze/clarity/vignette signed
  -100..100, glow 0..100, vignette midpoint/feather/roundness,
  grain size/roughness. JSON/copyWith/signature/spatialParams/
  spatialMerge (detail follows last layer setting the amount).
  Old positive-only projects load unchanged.
- Colour > Adjust > Effects: underline tabs Effects (Texture,
  Clarity, Dehaze) / Vignette (Amount, Midpoint, Roundness,
  Feather) / Grain (Amount, Size, Roughness) / Glow (Amount).
  Hollow white-ring thumb + thin track on all grade sliders,
  signed values (+14 style), long-press label reset kept.
- Detail section (audit fix): Sharpen + Noise Reduction/Color/
  Detail moved out of Effects into Detail.
- Color audit fix: B&W toggle (saturation -100/0) + white
  balance preset chips (Custom/Daylight/Cloudy/Shade/Tungsten/
  Fluorescent set Temp/Tint). No WB eyedropper in Colour panel
  yet (Qualifier eyedropper exists elsewhere) — gap, not faked.
- Native CPU still + photo compositor: dark-channel dehaze
  (erosion, airlight top 0.1%, transmission + bright guard,
  negative veil), texture (fine/coarse Gaussian detail,
  midtone mask, delta capped; Python halo guard not fully
  ported), signed clarity/vignette, vignette shape, glow
  bright-pass screen, grain cell size/roughness.
- GL video shader: same sliders; texture/glow/vignette-shape/
  grain-size in shader. GL dehaze is an APPROXIMATION (blur-tap
  dark channel, fixed airlight) — preview may differ slightly
  from CPU still/photo export. Stated, not hidden.
- Photo Editor adjustment: Texture/Clarity/Dehaze/Vignette
  signed + Grain/Glow sliders; spatial map rides compositor,
  clarity not double-applied.

## Audit vs screenshots
- Light: complete (Exposure/Contrast/Highlights/Shadows/
  Whites/Blacks/Brilliance/Fade + curves + Auto Grade).
- Color: Saturation/Vibrance/Temp/Tint/HSL Color Mix/wheels/
  curves + now B&W + WB presets. Gap: WB eyedropper.
- Blur: Mask Blur under Colour; no lens-blur/bokeh panel in
  Adjust — gap, not faked.
- Detail: now its own section. Gap: sharpening Radius/Detail/
  Masking sub-sliders (no engine) — not faked.
- Optics: Perspective H/V under Geometry. Gap: chromatic
  aberration/defringe/lens profile in grade engine — not faked.
- Quick Actions/home tiles in screenshots: not claimed.

## Proof (other/stock picture, Python engine)
photo_proofs/dehaze_texture_2026_12_22/proof_grid.png
- Synthetic haze MAE 74.74 -> Dehaze +80: 28.44
- Dehaze -60: mean 62.9->121.0, sharpness 213->81 (adds haze)
- Texture +80 sharpness 213->401; Texture -80 ->86
- Glow +80 mean 62.9->65.3; Vignette +80 corner 21.3->9.1;
  Grain +80 visible, std 54.3->54.5

## Not proven
- No Dart/Kotlin compiler on VM: compile owed CI + Sheroz
  Oppo/browser eye. Nothing pushed.
