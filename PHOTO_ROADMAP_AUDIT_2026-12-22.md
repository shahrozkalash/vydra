# Vydra Photo Roadmap Audit + Phase 1 — 2026-12-22

Scope: photo editor only. No video/audio/design code changed.
Local only, not pushed. No Dart/Flutter compiler on VM — compile
+ Sheroz Oppo/browser eye still owed. Helpers: general only,
nothing adopted unmeasured.

Status key: Implemented / Partial / Missing / Needs verification.
"Implemented" = wired in photo UI + engine path exists; device
proof still owed where noted.

## A. Light and tonal
| Item | Status | Evidence |
|---|---|---|
| Exposure | Implemented | Photo Adjust slider |
| Contrast | Implemented | Photo Adjust slider |
| Brightness | Partial | Slider exists, engine field is `brilliance` (mid-tone lift, not plain brightness) |
| Highlights | Implemented | "Highlights recovery" slider |
| Shadows | Implemented | "Shadow fill" slider |
| Whites / Blacks | Implemented | Sliders |
| Auto tone | **Implemented Phase 1** | Develop → Auto tone; `photoAutoTone` heuristic, own adjustment layer, undoable |
| Temperature / Tint | Implemented | Sliders (WB eyedropper in photo panel: Missing) |
| Dehaze / Clarity / Texture | Implemented | Signed sliders (22 Dec round) |

## B. Colour
| HSL mixer | Implemented | Color Mix 8 bands H/S/L |
| RGB curves | Partial | M/R/G/B channels, 3 sliders each (shadows/mid/highlights), not draggable point curve |
| Colour grading wheels | **Implemented Phase 1** | Adjust → Colour grading, band + hue + amount; engine wheels already in LUT |
| Split toning | **Implemented Phase 1** | Shadows + Highlights bands together |
| Vibrance / Saturation | Implemented | Sliders |
| Custom LUT `.cube` import | Missing | No parser/importer anywhere |

## C. Local adjustments / masking
| Brush masks | Implemented | Mask Brush paint/erase, size/softness/strength, saved strokes |
| Linear gradient mask | Missing (photo) | Shape-layer fill gradients exist; no gradient mask on adjustment |
| Radial gradient mask | Missing (photo) | — |
| Subject selection | Partial | Background Eraser / Finder subject alpha exists; not a Lightroom-style select-subject mask |
| Sky selection | Missing | Qualifier can select blue range; no sky model |
| Background selection | Partial | Via Background Eraser / mask invert, not one-tap |
| Mask inversion | Implemented | Invert mask button |
| Feather / edge refine | Implemented | Selection feather + contract/expand |
| Independent adjustments per mask | Implemented | Adjustment layer + its mask; stack multiple |

## D. Detail / quality
| Sharpening | **Implemented Phase 1 (UI)** | Engine/spatial existed; photo slider added. Radius/Detail/Masking: Missing |
| Luminance NR | **Implemented Phase 1 (UI)** | Slider added |
| Colour NR | **Implemented Phase 1 (UI)** | Slider added (+ NR detail, reset 50) |
| Lens distortion | Missing | No engine |
| Chromatic aberration | Missing | No engine (defringe too) |
| Perspective/geometry | Partial → **UI Phase 1** | Perspective H/V sliders added; crop/rotate/straighten already in Canvas |

## E. Presets / creative
| Built-in presets | Implemented | Develop profiles Standard/Vivid/Portrait/Landscape |
| Create/save/rename/delete custom | **Implemented Phase 1** | Develop → My presets; own JSON file in app documents, photo-isolated |
| Film-look presets | **Implemented Phase 1** | Matte Film / Warm Film / Mono Film profiles |
| Grain / Vignette | Implemented | Signed vignette + grain amount (size/roughness in video Colour; photo amount only — Partial) |
| Before/after | Implemented | Before toggle, Split, hold-to-compare |
| Copy/paste settings | **Implemented Phase 1** | Adjust → Copy/Paste settings (in-session; Copy Edit reference-match exists local, unwired) |
| Reset individual / all | **Implemented Phase 1** | Long-press slider label = reset one; Reset all chip; Develop Reset |

## F. Workflow / files
| Import photos | Implemented | Add Photo layer |
| JPEG/PNG/WebP | Needs verification | Picker/decoder dependent; WebP not explicitly handled in photo code |
| RAW | Missing | No decoder; do not claim |
| Batch editing / export | Missing | — |
| Export original resolution | Partial | Full canvas size export; canvas may differ from source photo size |
| Export quality/format | Implemented | JPG/PNG + quality slider |
| Preserve metadata | Missing | No EXIF/ICC preservation found |
| Project save/reopen | Implemented | PhotoDoc in project, layers/grade/masks persist |

## Non-destructive / history
Implemented: original untouched, adjustment layers, undo/redo
(project snapshots), reset, reproducible grade JSON.
Needs verification on device: large-image performance, corrupted
file handling, preview-vs-export colour match (GL dehaze is an
approximation vs CPU still — known, stated).

## Phase 1 changes (photo-isolated)
- `app/lib/photo_develop.dart`: `photoAutoTone`, film profiles,
  wheel hue/amount helpers, `PhotoPreset` + JSON encode/decode
  (corrupt entries skipped).
- `app/lib/main.dart` photo sections only: Detail (Sharpen/NR),
  Geometry (Perspective H/V), Colour grading sliders,
  Copy/Paste/Reset-all, long-press slider reset, Develop
  Auto tone + film chips + My presets (save/rename/delete/apply).
- `app/test/photo_phase1_test.dart`: 6 tests (auto tone dark/
  bright/cast, wheel round-trip + exact neutral, split tone,
  preset JSON + corrupt skip, film profiles non-neutral).
  Not run — no Dart compiler on VM; CI owed.
- Proof (other/stock picture):
  `photo_proofs/photo_phase1_2026_12_22/proof_grid.png`
  Dark input median luma 0.106 → Auto tone 0.351
  (exposure +89, contrast +20); split-tone blue shift +0.061.
  Python mirror of the Dart formulas — direction/magnitude
  proof, not a device render.

## Regression smoke
- Brace/paren balance: main.dart, photo_develop.dart, test — balanced.
- Changed files: photo_develop.dart, main.dart (photo panels
  only), new test, this doc, proof grid. No video/audio/design
  files touched; shared GradeSettings/project.dart untouched.
- Full build/lint/device smoke: NOT run (no compiler) — owed CI.

## Next gaps (Phase 2+, not faked)
`.cube` LUT import, linear/radial gradient masks, subject/sky
selection masks, lens distortion + CA, RAW, batch, EXIF/ICC,
WB eyedropper in photo panel, draggable point curves,
sharpen Radius/Detail/Masking, grain size/roughness in photo.
