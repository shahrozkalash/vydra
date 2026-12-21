# Stage core upgrade — 2026-12-21 (Sheroz: "don't patch, upgrade like developers")

## Root cause (not a patch target)
Preview had no canvas/background model: clip transform moved the
VideoPlayer texture inside a cover-sized rect; exposed area showed
whatever was behind / texture edge streaks (left blur at X 67%,
2.26s). Diamond button only opened a panel (CapCut: tap adds).
Easing was fixed named curves, no graph.

## Core rebuild
- `app/lib/stage_core.dart`: CanvasBackground layer (solid default,
  gradient / blur-fill only as explicit user style), StageFit,
  StageTransform (centre/scale/rot/opacity, mediaRect,
  uncoveredFraction), BezierEasing (presets = control points,
  custom `bezier:x1,y1,x2,y2`, Newton solver, graphPoints),
  DiamondState, preview-min-share panel rule.
- `project.dart`: kfEase now evaluates BezierEasing (preview =
  export model; native kfEase mirror must adopt same curves —
  presets approximate old polynomials, custom curves need native).
- `main.dart`: explicit black canvas background layer under the
  picture; clip transform via StageTransform + hard ClipRect +
  opacity; CapCut diamond button on selected clip/text/overlay
  bar (hollow tap=add, filled yellow tap=remove, long-press=
  panel); easing graph editor with draggable handles in the
  Keyframes panel. Portrait preview already fixed 56% height —
  panel never shrinks/hides it.
- Markers: existing big diamonds (15px, yellow 18px on playhead,
  tap seek, long-press delete) kept.

## Proof (tools/stage_core_proof.py, other/synthetic material)
- Moved X 67%: old exposed strip std 35.67/17.05 (streak),
  core strip std 0.0 clean solid background, 61px strip.
- Identity render byte-exact.
- linear(0.37)=0.3700, easeOut(0.5)=0.6846, easeInOut(0.5)=0.5000,
  monotonic. Diamond states verified.
- Proof grid: photo_proofs/stage_core_2026_12_21.png

## Honest gates
- No Dart/Flutter on VM: compile owed CI on push, then browser
  check (parent) + Sheroz Oppo eye.
- Native export kfEase mirror: update to bezier for custom
  curves; background in export composite must match canvas
  background (currently black assumption).
- Background style picker UI (solid/gradient/blur choice) not
  yet surfaced; model + default wired.
