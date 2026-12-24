# pro_clarify_suite_v4_1 check — 2026-12-24 (local, not pushed)

External file `workspace/user/files/pro_clarify_suite_v4_1_18_ap1q.py`
(931 lines, OpenCV/NumPy, no pretrained models) verified file-by-file
against Vydra `tools/color_grade.py` on 6 other/gate21 pictures
(512px wide) + synthetic ground truths built from them. Adopt only
proven; own implementation, no copied code.

## Adopted into color_grade.py (Python engine, app wiring owed)
1. **HSL partition-of-unity weights** in `_apply_hsl_mixer`
   (Vydra band centres kept). Old sigma-18 gaussians summed
   0.50 (hue 90/150) to 1.50; all-band sat+0.5 on a hue strip
   landed S mean 0.841, std 0.041, min 0.743. Cosine partition
   weights sum exactly 1.000 at every hue; adopted version
   S 0.858, std 0.0000, min=max=0.858. Trade-off: single-band
   reach is broader (green-only sat+1: S at hue 90 = 0.860 vs
   0.882 at centre 120; red/yellow/aqua untouched 0.603).
2. **Defringe / CA** — new grade key `defringe` 0..1 (default 0,
   exact no-op, neutral grade unchanged), `_apply_defringe`
   edge-gated Lab chroma median, stage after noise reduction.
   Fills the Optics CA/defringe gap noted 2026-12-22.
   Synthetic ±2px R/B shift on 6 pictures: fringe MAE 4.53 ->
   4.26 @0.5 -> 3.97 @1.0 (external file: 4.14 / 3.86).
   Proof: `photo_proofs/pro_clarify_2026_12_24/proof_grid.png`.
   Dart/Kotlin panel + native twin still owed; not in app yet.
3. **Stage-cache design** (not code): external session downstream
   slider change 0.35s -> 0.05s, byte-identical to fresh render,
   upstream change also identical. Adopt as design for the Dart
   photo compositor; no Python session exists to patch.

color_grade self-check after adoption: **60/60 passed**.

## Proven but Vydra already equal/better — not adopted
- Identity: neutral config exact on 6/6 (MAE 0, max 0); 16-bit
  PNG round-trip exact; white stays 255 at +0.5/+1/+2 EV,
  monotonic. Vydra exposure already linear + soft shoulder.
- Guided filter subsample: 6MP 1.04s -> 0.08s (sub2) / 0.04s
  (sub4), MAE vs full <0.1 level. Useful speed idea; Vydra
  texture/dehaze do not use a guided filter today.
- Auto WB (Minkowski p6): cast metric 21.05 -> 16.83, MAE to
  original 10.63; Vydra auto_wb 17.02 / 9.26. Equal, keep ours
  (ours also has eyedropper + skin protect).
- Vibrance skin protection direction correct (skin patch MAE
  6.7 vs saturated blue 13.7); Vydra already skin-safe.

## Rejected — measured worse than Vydra
- **Dehaze**: synthetic haze t=0.55 MAE 39.82 -> pro 20.01
  (omega 0.85) vs Vydra 18.06 (amount 1.0); t=0.40: pro 26.14
  vs Vydra 13.43. Also no signed negative dehaze (omega<0 =
  identity); Vydra dehaze is signed.
- **Denoise**: PSNR sigma8 pro 35.17 vs Vydra NR 35.44;
  sigma16 pro 31.87 vs Vydra 32.43.
- **Presence texture/clarity**: step-edge halo +22/-17 levels
  at 1.0/1.0 (default +5/-4); Vydra texture halo +5/-6 at 0.8.
  Flat-noise std 3.01 -> 3.40 at 0.5/0.5.
- **Sharpen**: default halo +17/-14 levels on a 140-level step.
- **Tone 5-zone**: anchors not exact (black 0->6, white
  255->249 at shadows+0.5/highlights-0.5/contrast+0.2).
- **Default pipeline as-is**: always-on denoise+dehaze+presence
  darkens every picture (mean -1.5 to -10.5), black clip up to
  18.07% on one picture, 13.55s at 6MP. Sharpness rises
  (e.g. 787->1318) but at that cost. Do not ship defaults.
- EXIF preservation unproven in test (synthetic EXIF not carried
  to JPEG out); 16-bit PNG exact. Orientation code present.

## Verdict
Useful file, 2 real wins adopted (HSL weights, defringe) + 1
design (stage cache). Rest duplicates Vydra or measures worse.
Nothing pushed; app wiring for defringe + HSL parity in
Dart/Kotlin/GL owed, Sheroz eye gate.

## App wiring round (same day, Sheroz: keep better, replace ours)
- Dart HSL mixer: Gaussian replaced by partition-of-unity cosine
  weights (grade_lut.dart); weight sum 1.000 at every hue vs
  0.50-1.50 before (measured strip).
- Defringe wired end-to-end local: GradeSettings.defringe 0..100
  JSON/copy/signature/spatialParams/spatialMerge; Adjust >
  Effects > Optics tab slider + Photo Develop Optics slider;
  web RGBA 5x5 chroma-median pass; native CPU still 5x5;
  GL video shader 3x3 approximation (uDefringe). Synthetic CA
  on 6 other pictures: fringe MAE 4.83 -> 4.28 @100 (5x5 chroma
  mirror; Python Lab version 4.53 -> 3.97).
- Tests added grade_effects_test (defringe round-trip/spatial,
  identity + fringe cut); not run — no Flutter/Dart/Kotlin on
  VM, CI + Sheroz eye gate. Nothing pushed.
- Proof: photo_proofs/pro_clarify_adopt_2026_12_24/proof_grid.png

## v4.2 check (same day, Sheroz uploaded pro_clarify_suite_v4_2)
Diff vs v4.1 is only two changes: (1) denoise replaced with
noise-aware NLM (Immerkaer sigma estimate, clean gate
sigma<=1 level, h=0.7*sigma, correction-delta on float),
(2) dehaze default omega 0.35 -> 0.0 (opt-in). Everything
else byte-identical, so v4.1 verdicts stand.

Measured on 6 gate21 other pictures, added Gaussian noise:
- PSNR sigma4/8/16/25: v4.2 NLM 38.75/35.08/31.02/28.23;
  v4.1 denoise 37.25/35.15/31.89/28.73; Vydra fixed
  0.5/0.5/0.5 38.45/34.44/29.27/25.64; fixed 1/1/0.5
  35.15/34.62/32.97/30.74. NLM wins only at sigma4.
- Clean pictures: v4.2 exact identity 6/6 (gate works,
  est 0.22-0.62 levels); v4.1 MAE 1.37, Vydra 1/1/0.5
  MAE 2.26 — the clean gate is the real win.
- Speed 6MP: NLM 10.52s vs Vydra NR 0.50s. Too slow to
  adopt as the core, and PSNR-worse at real noise levels.
- Default pipeline: mean delta -5.17 -> -0.67 with dehaze
  off (black clip still up to 18.0% from other defaults).
  Vydra dehaze already defaults 0/opt-in; nothing to adopt.

Adopted instead (own implementation): **noise-aware auto
NR** — Immerkaer estimator + grid-searched anchors mapping
estimated sigma to Vydra's existing bilateral NR settings
(est 3.6->lum0.7/det1.0, 6.8->0.85/1.0, 12.8->1.0/0.75,
19->1.0/0.5, clean<=1 exact no-op). Auto PSNR
39.75/36.65/33.36/30.76 — beats NLM, v4.1, and both fixed
Vydra settings at every noise level; clean exact 6/6.
Wired local, not pushed: color_grade.py
noise_reduction {"auto": 0..1} (manual wins when higher),
GradeSettings.nrAuto JSON/copy/signature/spatialParams/
spatialMerge, Auto Noise Reduction sliders (video Detail +
photo Develop Detail), web RGBA applyAutoNrRgba, native
CPU still estimator+anchors; GL video export cannot
measure per-frame noise, so auto maps to proven mid-noise
settings (0.85/0.85/1.0 x amount) when manual NR unset —
honest approximation. Tests: color_grade self-check
60/60; Dart autoNrTests added, not run (no Flutter on VM),
CI + Sheroz eye gate.
Proof: photo_proofs/pro_clarify_v42_2026_12_24/proof_grid.png
