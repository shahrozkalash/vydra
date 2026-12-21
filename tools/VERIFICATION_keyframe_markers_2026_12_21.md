# Keyframe marker visibility — 2026-12-21

Sheroz (voice): "I can't see on the video where the keyframe was added."

## Cause
- Timeline diamond was 7 px blue on an 11 px target, lost on filmstrip frames.
- Tapping a diamond DELETED the keyframe (no select/seek), panel time chips also deleted on tap.
- No selected/playhead highlight, no time labels on the lane.

## Fix (app/lib/main.dart, local, not pushed)
- `_kfDiamond`: 32 px touch target, 15 px diamond, white 2 px edge, dark halo disc + shadow.
  Selected (playhead within 150 ms): 18 px, yellow fill, yellow ring.
  Semantics label "Keyframe at <time>".
- All lanes wired: V1 clip move + FX strength, Text lane, overlay video lane.
  Tap = seek to keyframe + open Keyframes panel on that target (`_kfSeekTo`).
  Long-press = delete (old tap-delete behaviour, now deliberate).
- Keyframes panel: mini strip (item span bar, big diamonds at true positions,
  white playhead line, start / playhead / end times), time chips now SEEK
  (absolute edit time, yellow-selected within 150 ms), explicit
  "Delete this keyframe" chip when playhead is on one, Clear all kept.

## Proof
- Before/after grid: photo_proofs/keyframe_markers_2026_12_21/proof_grid.png
  (mock filmstrip at true marker sizes; not an app screenshot).
- Bracket balance checked; no Dart/Flutter on VM — compile owed CI/browser after push.
- Parent: include main.dart in follow-up push, then browser-check add keyframe → diamond visible, tap jumps, playhead-on = yellow.
