# Sharpen + CA verification — 2026-12-25

Upload: `vydra_sharpen_ca_22_u1yu.py` (Sheroz). Measured on 6
gate21 other pictures at 1080 long edge, synthetic truth.
Adopted as Vydra's own engine (`tools/sharpen_ca_tools.py`),
improved, wired everywhere. Not copied.

## Sharpen (Amount/Radius/Detail/Masking)

Blur-recovery PSNR (higher better), blur sigma 0.8:
blurred 47.52; old Vydra amount 100: 48.44; old detail 200:
48.76; new amount 50/detail 25: **51.76**; detail 50: 52.79.
Blur sigma 1.2: old 43.42; new 44.66; detail 100: 47.07.
Noisy (blur+noise sigma 4): input 35.90; old 34.42 (hurts);
new 34.82; new+masking 70: **35.92** (flat areas protected).
Halo step edge overshoot: old -0.0020; new detail 25: +0.0049.
Flat noise sigma 4: old std 4.34; new detail 25: 4.55;
detail 50+masking 70: 4.00 (unchanged).

Improvement added (proven): noise-adaptive threshold
`t = 0.012*(1-detail) + 2*noiseSigma` (Immerkaer estimate).
Clean: 51.76 -> 51.73 (-0.03 dB); noise4: 34.82 -> **35.54**;
noise8: 29.15 -> **29.90**.

App mapping: Amount slider 0..100 -> engine 0..1.6 (50 = the
proven 0.8); Radius 0.5..3.0 px at 1080 long edge (default
1.0); Detail 0..100 (default 25); Masking 0..100 (default 0,
Lightroom-style edge protection for skin/sky).

## Radial CA correction + Auto CA

Synthetic radial CA, MAE (lower better): R1.003/B0.997 input
1.074 -> auto correction **0.165** (true-scale 0.163); old
defringe alone 1.089 (worse than nothing). R1.005/B0.995:
1.733 -> **0.158**. No-CA pictures: auto harm 0.016 vs old
defringe harm 0.291. Estimator runs at 720px (error ~3e-5,
0.21 s/img), correction full-res cubic (bilinear in
Dart/Kotlin/GL twins).

App: Optics -> CA Red / CA Blue sliders -100..100 (scale
1 + v*0.00006) + Auto CA chip (video + photo) that estimates
from the current still and sets both sliders.

## Defringe replaced

Old chroma-median defringe damaged clean edges (clean MAE
0.254 at 100, fringe tests worse than input). New Defringe =
purple-gated desaturation on hard edges only (clean MAE
0.003). Radial fringes are fixed by CA correction above.

## Also fixed

- Web photo compositor silently dropped Sharpen (now runs
  CA -> Defringe -> Sharpen).
- `GradeSpatial` (plugin Dart) dropped texture/dehaze/glow/
  defringe/nrAuto/polish/vignette-shape/grain-detail before
  the native pass; all fields now carried.
- `scalePhotoGrade` dropped defringe/nrAuto; fixed.

## Wiring

Python engine; Dart RGBA (web photo) + estimator; Kotlin CPU
still; GL video shader (threshold without per-frame noise
estimate — GL has no CPU pixels; honest approximation);
GradeSettings JSON/merge/signature/spatial; video + photo
Detail (Sharpen/Radius/Detail/Masking) and Optics (Defringe/
CA Red/CA Blue/Auto CA) sliders; Dart tests.

Proof: `photo_proofs/sharpen_ca_2026_12_25/proof_grid.png`
(other pictures: blurred -> sharpened, CA fringe -> auto fix,
estimator recovered R0.9960/B1.0040 for a 1.004/0.996 fringe).

Gates: CI build + Sheroz Oppo/browser test. GL sharpen/CA
compile is CI-only (no Flutter/Kotlin on the VM).
