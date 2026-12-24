# Three tools round — 2026-12-25 (+ v2 same day, Sheroz: make better, push)

Upload: `vydra_three_tools_v4_21_le58.py` (Texture Web-Drop, WB
Eyedropper, Lens Blur + depth_from_box/SubjectTracker). Measured
vs Vydra on gate21 other pictures + synthetic ground truth;
adopted parts rebuilt as Vydra's own, worse parts rejected.

## Measured verdicts

**Lens Blur — adopted.** Foreground bleed 2px outside a sharp
subject: upload/adopted R=0.200 (= background, zero bleed) vs old
gaussian mask composite 0.484; normalized-convolution also 0.200.
Bokeh: bright dot disc centre 1.000 / edge@14px 0.155 (real disc)
vs gaussian 0.195/0.173 (no disc). depth_from_box on gate21:
centre depth 0.00, corners 1.00, 0.92s. SubjectTracker held a
moving synthetic subject 5/5 frames.
→ `tools/lens_blur_tools.py` (layered aperture blur, disc/polygon,
highlight bloom, GrabCut depth + guided refine, tracker).
App: Mask Blur gains **Lens mode** (region = sharp subject,
outside disc-blurs with bloom): `MaskBlurRegion.mode` JSON/
signature/spatial map (old JSON loads as mask), plugin Dart spec,
Kotlin CPU still (highlight-boosted blur + inverted weight), GL
video (`uMaskLens`, 12-tap disc), panel Mask/Lens chips, Dart
`applyLensBlurRegionRgba` + tests. Honest gaps: app lens is
region-based, not full depth layers (Python has depth); web
photo compositor does not render project mask-blur yet, so the
Dart region function is tested but not called there; Kotlin/Dart
uncompiled on VM — CI + Sheroz eye gate.

**Texture — adopted + web-drop fixed.** Stochastic seamless
tiling repeat-correlation @tile = 0.000 vs naive tile 1.000;
grain std 0.0615 kept, cache 0.17s → 0.03s, frame_index rolls
grain for video. → `tools/texture_tools.py` (periodic
decomposition, stochastic tile, content-keyed cache, midtone
tone, luma-drift removal, edge warp).
The actual named gap was Texture/Clarity/Grain/Glow sliders
silently dropped by the web compositor (spatial, grade matrix
cannot carry them). Fixed: `applyTextureRgba` /
`applyClarityRgba` / `applyGrainRgba` / `applyGlowRgba` in
grade_lut.dart mirroring the GL shader formulas, wired into the
web adjustment-layer pass. Identity at 0, alpha untouched.
Gap: no in-app texture-image picker UI yet (Python overlay only);
grain slider is the in-app grain.

**WB Eyedropper — partially adopted, CAT16 rejected.** Known-cast
ground truth MAE: upload CAT16 eyedropper 8.22/5.65/15.56
(warm/cool/green) vs Vydra diagonal gains 5.10/3.29/7.85; upload
auto gray-edge also worse (9.40/6.06/13.02 vs 6.84/6.01/7.39).
Kept ours, adopted upload's guards: clipped/dark sample
rejection (old accepted both and tinted from garbage),
multi-tap averaging, highlight-knee blend (clipped white stays
255,255,255 vs old 223,255,255). Eyedropper skin_protect
0.5→0.25 measured better (warm MAE 5.10→4.05, cool 3.29→3.15,
6 pics). Final proof (4 pics): MAE warm 3.19 / cool 2.82 /
green 8.33.
App: **WB eyedropper chip** in Colour section — arm, tap a
grey/white spot on stage, Temperature/Tint set via
`wbEyedropperTempTint` (same ratio-gain projection as continuity;
clipped/dark taps rejected with plain message). Photo-editor
tap uses the same stage layer; sample is the current still.

## Tests / proof
- `tools/three_tools_proof_2026_12_25.py` →
  `photo_proofs/three_tools_2026_12_25/proof_grid.png`
  (original | lens | cast | WB fix | texture, gate21 picture).
- Dart tests added to `app/test/grade_effects_test.dart`
  (threeToolsTests) — not run, no Flutter on VM.
- Nothing pushed. Say push and I push.

## v2 — made better, measured (Sheroz order, same day)

**WB:** exact temp/tint projection (`projectTempTint`, eyedropper
+ Smart Continuity): round-trip tint error max **30 slider points
-> 0** (old approx ignored tint's R/B terms). Python eyedropper:
skin_protect 0.25->0.15 grid-searched (6 gate21 x 4 casts: warm
4.07->3.70, magenta 4.80->4.62, cool 3.17->3.12, green 7.79->7.86);
per-pixel valid sampling — a tap patch 70% clipped white now
corrects (MAE 3.70) instead of rejecting the tap.
**Lens:** Python layers adaptive 9/17/25 by radius (smooth-ramp
MAE vs 49-layer ref 1.17->0.66 levels at 17, bleed still 0.200,
bokeh centre 1.000). Kotlin CPU boost no longer clamped to 1.0
(bloom energy was thrown away). GL discAt filled 3 rings
(12/8/4 taps, area-weighted) — was donut bokeh. Dart region disc
3 narrower box passes (impulse corner/edge 0.52->0.41).
**Texture/Grain:** Dart grain bilinear value noise (zero-steps
64%->~0, p99 step 0.83->0.37, amplitude x1.34 keeps std).
Python layer periodic-decomposed so frame roll is seamless
(seam gradient 0.20->0.10 vs typical 0.18); cache is true LRU.
Tests: Dart exact-projection + grain-continuity added (CI gate,
no Flutter on VM); Python proof re-run, numbers above.
