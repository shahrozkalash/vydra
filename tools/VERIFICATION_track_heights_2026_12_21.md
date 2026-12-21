# Track heights — 2026-12-21 (Sheroz, voice call)

Order: video track keep high (a bit high is okay, keep like that);
text track and audio track a bit thinner than the video track.

## Before (portrait, what Sheroz was looking at)
Video V1 48px, Text 34px (71% of video), Audio A1 40px (83%) — too close.

## After (app/lib/main.dart, _buildTimeline + _timelineEstimate mirror)
| Tier | Video | Text | Audio |
|---|---|---|---|
| Portrait | 48 | 24 (50%) | 26 (54%) |
| Normal | 48 | 24 (50%) | 26 (54%) |
| Slim | 44 | 22 (50%) | 24 (55%) |
| Mini | 40 | 20 (50%) | 22 (55%) |
| Landscape | 26 | 14 (54%) | 16 (62%) |

- Audio height split out from the shared lane height: A1 + extra audio
  tracks use the thinner audioHeight; extra VIDEO tracks keep laneHeight
  (portrait 40) so video lanes stay high.
- Scale guard + portrait fill-height scaling updated in both
  _buildTimeline and its _timelineEstimate mirror, so ratios hold when
  lanes shrink/grow and the dock allocation does not drift.
- Header chips use the same lane heights; 14px icon fits the 24px text lane.
  Text clip inner height 16px fits the 10.5px label.

Proof: photo_proofs/track_heights_2026_12_21/proof_grid.png
(constants parsed/asserted from main.dart by the proof script).

Honest: local only, Dart compile owed (no Dart on VM) — include
main.dart in follow-up push, then browser-check.
