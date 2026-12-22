# Tool wiring audit — 2026-12-22

Scope: the 22 local-only tools in `VYDRA_TOOL_COUNT_2026-12-21.md`
(17 extra + Fill/Flare/Clean Cut/Multicam/Nested Sequences)
plus Live Filters, Copy Edit, Eraser, Enhancer = **26 rows**.
Base: `TOOL_PLACEMENT_AUDIT_2026-12-22.md` (Sheroz rule: all tools
under their main family, none hidden in More, no fake tiles).
This audit only maps family + engine route + honest limits.
**No `main.dart` edit made here; no tile may be added before its
handler exists** (fake-tile ban).

## How to read this

- **Main family** is one of Trim / Text / Overlay / Effects /
  Colour (video editor, portrait family row in `_nxFamilyTools`)
  or Photo Adjust / Photo Mask / Photo Text (photo editor dock
  cases 1/2/3 in `_photoDockTiles`). A secondary family is listed
  only where the same engine honestly serves both surfaces; the
  tile lives in the main family, never duplicated as a fake.
- Where this audit refines the placement audit's grouping
  (Mask Edge Refine, White Edge Remover, Studio Preset, Light
  Strip), the reason is stated in the row. Placement intent is
  unchanged: under the main tool, reachable, not in More.
- **Engine route** = what exists today and what wiring actually
  needs. Routes used below:
  - **Dart-ready** — Dart twin file exists, not imported/wired;
    wiring is import + panel row + preview/export parity check.
  - **Dart-partial** — related Dart exists in-app but is not this
    tool's engine; do not claim the tool from it.
  - **Python→native twin** — measured classical Python in
    `tools/`; needs a Dart/Kotlin/GL twin (photo tools ride the
    `mobile_video_pro` photo-composite pass, as Background
    Eraser/Enhancer already do) + parity proof vs Python numbers.
  - **Python→plan/FFmpeg** — timeline/export logic; needs
    `plan_engine.dart`/export filtergraph wiring, not a pixel twin.
  - **Brain-gated** — quality depends on a Finder/Tracker/Erase/
    Super brain that must pass its real-material gate first;
    classical fallback must be labelled as fallback.
- **Honest limits** are taken from each tool's
  `tools/VERIFICATION_*.md`; "local only" means measured on
  other/stock pictures or synthetic ground truth on the VM,
  not proven on Sheroz's Oppo, not pushed, not live.
- Compile gate for every row: no Dart/Flutter compiler on this
  VM, so first Actions build + Sheroz Oppo/browser eye are owed
  after any wiring. Nothing below is "done" until then.

## Summary board

| # | Tool | Main family | Secondary | Engine route | In-app today |
|---|---|---|---|---|---|
| 1 | Blend Key | Overlay | Photo Mask | Python→native twin | No handler |
| 2 | Cylinder Text | Photo Text | Text | Dart-ready (unimported) | Layer type only |
| 3 | Dark Circles | Photo Adjust | — | Python→native twin | No handler |
| 4 | Face Fix | Photo Adjust | — | Python→native twin | No handler |
| 5 | Hair Masking | Photo Mask | Overlay (Cutout) | Python→native twin, brain-gated | No handler |
| 6 | Halftone | Colour | Effects | Dart-partial + Python→twin | Simple clip FX only |
| 7 | Highlight + Magnifier | Effects | Overlay | Python→native twin, brain-gated | No handler |
| 8 | Light Strip | Effects | Photo Adjust | Python→native twin | No handler |
| 9 | Lip Color | Photo Adjust | — | Python→native twin | No handler |
| 10 | Mask Edge Refine | Photo Mask | Overlay (Cutout) | Python→native twin | Mask-edge slider only |
| 11 | Portrait Retouch | Photo Adjust | Colour | Python→native twin | No handler |
| 12 | Poster Maker | Photo Text | Text | Dart-partial + Python→twin | Design templates only |
| 13 | Studio Preset | Photo Adjust | Colour | Python→native twin | No handler |
| 14 | Vanishing Point Paint Text | Photo Text | Text | Dart-partial + Python→twin | Perspective tool only |
| 15 | White Balance Fix | Colour | Photo Adjust | Python→native twin | Temp/Tint sliders only |
| 16 | White Edge Remover | Photo Mask | Overlay (Cutout) | Python→native twin | No handler |
| 17 | Design Space | Photo Text* | Text | Dart, imported | Home entry live-local |
| 18 | Fill | Effects | Overlay | Python→plan/FFmpeg | No handler |
| 19 | Flare | Colour | Photo Adjust | Python→native twin | No handler |
| 20 | Clean Cut | Trim | — | Python→plan/FFmpeg | No handler (tile removed) |
| 21 | Multicam | Trim | Overlay | Python→plan/FFmpeg | No handler |
| 22 | Nested Sequences | Trim | Overlay | Python→plan/FFmpeg | No handler |
| 23 | Live Filters | Colour | Effects | Dart-ready (unimported) | No handler |
| 24 | Copy Edit | Colour | Photo Adjust | Dart-ready (unimported) | Copy/Paste settings only |
| 25 | Eraser | Photo Mask | Effects | Native, wired | **Background Eraser wired** |
| 26 | Enhancer | Photo Adjust | Colour | Native + ONNX, wired | **Enhancer wired** |

\* Design Space is its own studio with a home entry (placement
audit); Photo Text is its closest forced family for this map,
not a proposal to bury it inside Photo.

---

## Video families

### Trim

#### 20. Clean Cut (I-frame)
- **Family:** Trim — it changes where a cut can land; beside
  Split/Trim, never More.
- **Engine:** `tools/keyframe_codec_tools.py` (inspect/extract/
  force codec I-frames via ffprobe/FFmpeg). Route:
  Python→plan/FFmpeg — port the keyframe probe + cut-snapping/
  force-keyframe export flags into `plan_engine.dart` + native
  export; no pixel twin needed.
- **Honest limits:** a dead "Clean Cut" tile was already removed
  once after Sheroz tapped it (build #115 sweep,
  `AI_EDITOR_PRODUCT_PLAN.md`) — re-adding before the handler
  works repeats that failure. Exact-frame cuts without
  re-encode are only possible at existing I-frames; forcing
  keyframes means re-encode (slower, quality cost) and must say
  so in UI. Local toolbox only, no in-app handler (one comment
  mention in `main.dart`).

#### 21. Multicam
- **Family:** Trim (angle cuts are edits); Overlay secondary
  only because angles stack as tracks.
- **Engine:** `tools/multicam.py` — audio-waveform
  cross-correlation sync, live angle switcher model, FFmpeg
  multicam filtergraph builder. Route: Python→plan/FFmpeg —
  sync math to Dart, cuts to timeline model, filtergraph to
  export plan.
- **Honest limits:** verified as an NLE module
  (`VERIFICATION_nle_modules.md`), including a fixed defect
  where an offset past source end silently shortened output —
  clamping warnings (`build_warnings`) must surface in UI, not
  be swallowed. Sync needs usable shared audio; silent/drifted
  angles will mis-sync and need manual offset. No timeline UI,
  no preview switching in-app today.

#### 22. Nested Sequences
- **Family:** Trim (compound clips on the timeline); Overlay
  secondary for compound-on-upper-track use.
- **Engine:** `tools/nested_sequences.py` —
  `CompoundSequenceEngine`, DAG-validated, cycle-refusing,
  flattens to leaf clips with timing/source ranges. Route:
  Python→plan/FFmpeg — port model + flattening to
  `project.dart`/`plan_engine.dart`; export renders the
  flattened leaves.
- **Honest limits:** flattening is proven (direct/indirect
  cycles refused, 3-level flatten exact in 3 cases), but that
  is data-model proof only: no compound-clip UI, no
  enter/exit-sequence navigation, no preview render of a nest
  in-app. Effects/opacity inside nests are modelled, not
  rendered. Biggest timeline-model change of the 26 — wire
  last among Trim tools.

### Text

No tool's *main* family is video Text. Cylinder Text, Poster
Maker, Vanishing Point Paint Text and Design Space are
photo/design-canvas tools first (Photo Text below) with Text
as secondary if a video-text variant is ever built. Putting
them under video Text today would promise clip-text behaviour
their engines do not have.

### Overlay

#### 1. Blend Key
- **Family:** Overlay — it composites a black/white-background
  asset over the clip (Screen/Multiply) instead of masking;
  Photo Mask secondary for the extract-alpha-to-PNG path.
- **Engine:** `tools/blend_key_tools.py` — corner-median
  background detect, `blend_key` (Screen/Multiply), pro path
  `extract_alpha` (unscreen/unmultiply) + levels fringe fix +
  transparent PNG. Route: Python→native twin — Screen/Multiply
  are blend modes (cheap, GL/Dart), alpha extraction is a
  per-pixel pass for the native compositor; parity vs Python
  MAE table.
- **Honest limits:** rail-channel assets extract near-exactly
  (composite MAE ≈0.3/255), but grey no-rail assets give only a
  lower-bound alpha (composite still right, PNG alpha
  understated — no classical fix without knowing foreground).
  A photo subject on black/white is **not** a blend asset
  (alpha MAE 0.08–0.14): UI must warn and route to Finder
  Cutout. Screen over-brightens coloured glow vs true alpha
  (25.1/255) — reel mode kept exact, extract mode is the
  colour-true route; label both. No handler in `main.dart`
  (`blend_math.dart` is Auto-Blend, a different tool).

### Effects

#### 7. Highlight + Magnifier
- **Family:** Effects (placement audit: Text/Design grouping
  superseded — the engine is mask-driven glow/spotlight/lens,
  not text); Overlay secondary since it rides a tracked mask.
- **Engine:** `tools/highlight_tools.py` — glow outline /
  spotlight / combined on any mask (colour, thickness, glow,
  dim, blur, feather), temporal EMA mask smoothing, magnifier
  lens 1–4× follow/static. Route: Python→native twin +
  brain-gated mask source (Tracker/Finder/Scene).
- **Honest limits:** highlight quality = mask quality. Tracker
  masks that are torso-focused or spill produce a wrong outline
  that is a mask fault, not an outline fault — do not ship
  claiming subject accuracy until the feeding brain passes its
  gate. Classical GrabCut refine is a fallback, not the
  product. No handler in-app (generic "highlight" hits in
  `main.dart` are grade highlights, not this tool).

#### 8. Light Strip
- **Family:** Effects (placement audit Effects/Overlay);
  Photo Adjust secondary — the reel is a Photoshop exposure
  strip, so the same engine should surface in Photo Adjust
  once the photo pass exists. One engine, main tile in Effects.
- **Engine:** `tools/light_strip_tools.py` — lasso strip →
  exposure layer (reel Exposure 4.01) → feather 20 px → drag
  mask; v2/v3 add Kelvin tint + skin protection. Route:
  Python→native twin (masked exposure pass; lasso/drag UI is
  the real work).
- **Honest limits:** warm tint can over-saturate skin on 2/4
  proof pictures (sat >1.4); Kelvin/skin-protect sliders must
  ship with it, not after. Local proof only, other pictures,
  no push, no handler.

#### 18. Fill
- **Family:** Effects — hole filling after object removal;
  Overlay secondary only as the mask's home. It is the partner
  of Eraser, not a colour tool.
- **Engine:** `tools/fill_tools.py` — frame borrowing first
  (real background pixels from other frames, phase-correlation
  alignment, optional Farneback flow), classical Telea/
  Navier-Stokes fallback only for pixels no frame can show.
  Route: Python→plan/FFmpeg or native video pass — frame
  access + alignment is export/native work, not a Dart slider.
- **Honest limits:** explicitly the **non-AI** fill layer; the
  AI eraser brain is separate and not duplicated here. Worst
  measured stretch (violent camera move) borrow PSNR drops to
  ~8–9.5 dB, no better than fallback — fast non-translational
  motion defeats borrowing and UI must not promise invisible
  removal there. Refused inputs leave no output file (keep
  that behaviour). No handler in-app.

### Colour

#### 6. Halftone
- **Family:** Colour (placement audit); Effects secondary
  because a clip-FX halftone already exists there.
- **Engine:** `tools/halftone_tools.py` — CMYK colour halftone
  (C15/M75/Y0/K45 print angles, dot gain, paper colour), mono
  newspaper screen, reel diagonal-gradient dot overlay with
  face-protect mask. Route: Dart-partial + Python→twin.
- **Honest limits:** `main.dart` already has a clip FX named
  Halftone, but it is a simple black-and-white print effect —
  it is **not** this tool (no CMYK screening, no gradient-dot
  overlay, no face protect). Counting it as wired would be a
  fake claim. Mono screen measured corr 0.9991 / MAE 0.0072
  locally; CMYK/face-protect need native-twin parity proof.
  Wire by upgrading the existing FX entry, not adding a
  second Halftone tile.

#### 15. White Balance Fix
- **Family:** Colour; Photo Adjust secondary (same correction
  on a photo layer).
- **Engine:** `tools/white_balance_tools.py` — shades-of-gray
  illuminant estimate (p=6) auto WB, neutral eyedropper WB,
  Temperature/Tint fine-tune, skin protection, luminance
  preserved. Route: Python→native twin (gain computation in
  Dart, apply via existing grade/LUT path where possible).
- **Honest limits:** Temp/Tint sliders already exist in-app,
  but auto-estimate + eyedropper do not — the photo roadmap
  audit lists "WB eyedropper in photo panel: Missing". Do not
  claim White Balance Fix from sliders alone. Auto WB is an
  illuminant estimate: strongly coloured scenes fool it, so
  eyedropper + sliders must remain as the correction path.
  Local proof only (4 casts removed on other pictures).

#### 19. Flare
- **Family:** Colour (placement audit); Photo Adjust secondary
  (born from a photo — rainbow streak on Sheroz's village
  photo, 2026-12-08).
- **Engine:** `tools/flare_tools.py` — veiling-glare estimation
  + scattering inversion, prismatic chroma suppression,
  evidence guards so a high local minimum is not automatically
  treated as flare. Route: Python→native twin (multi-scale
  veil estimate is the heavy pass; stills first, video after
  parity).
- **Honest limits:** bright uniform content (sky, white walls,
  snow) and frame-filling flare remain caveats; skin under a
  warm veil can still shift (v2 shirt hue shift 21.1°, better
  than v1's 28.4° but not zero). Added-highlight top-right
  glare case is a stated limit. No handler in-app; do not
  market as one-tap flare removal without strength control.

#### 23. Live Filters
- **Family:** Colour > Filters (placement audit; built inside
  the existing Filters tool — 71 is enough, no new tile).
  Effects secondary for spatial kinds (BG blur/replace,
  stickers, warp).
- **Engine:** Dart-ready — `app/lib/live_filters.dart` (17
  filters: colour matrices for `ColorFilter.matrix`, beauty,
  BG blur/replace, stickers, Big Head/Pinch warp specs) +
  measured Python reference `tools/live_filters.py` +
  `app/test/live_filters_test.dart`. Wiring = import + row in
  existing Filters panel + `ColorFiltered` preview; **not
  imported by `main.dart` today**.
- **Honest limits:** colour matrices are exact by construction;
  spatial effects are parameter specs whose rendering depends
  on Finder mask (BG) and face head box (stickers/warp) —
  classical fallback must be labelled, and BG/sticker quality
  is brain-gated. Test exists but has not run (no Dart on VM;
  CI owed). WhatsApp-inspired behaviour, own matrices/shapes,
  no copied assets.

#### 24. Copy Edit
- **Family:** Colour > Filters (placement audit; inside
  existing Colour/Filters, no new tile); Photo Adjust
  secondary.
- **Engine:** Dart-ready — `app/lib/copy_edit.dart`
  (fingerprint reference + source from sampled RGBA, build one
  4×5 matrix + vignette/grain, also yields Colour-slider
  values) + measured Python reference `tools/copy_edit.py`
  (Lab Reinhard + partial histogram match + skin-safe blend).
  Wiring = import + "Copy Edit" button in Filters panel →
  pick reference → analyse → apply; **not imported today**.
- **Honest limits:** Dart matrix is a fast preview/export
  approximation of the Python reference, not identical —
  parity must be measured, not assumed. Copies **global**
  lighting/colour/tone only, not local edits (sky-only,
  face-only relight need Finder/Scene masks, later). Photo
  Copy/Paste settings (Phase 1, in-session) is a different,
  already-wired feature — do not confuse the two in UI copy.

---

## Photo families

### Photo Adjust

#### 3. Dark Circles
- **Family:** Photo Adjust — beside Skin Retouch (same
  frequency-separation family).
- **Engine:** `tools/dark_circle_tools.py` — classical
  under-eye removal: locate under-eye band, cheek-referenced
  lift, frequency separation. Route: Python→native twin;
  verification suggests merging into the Skin Retouch tile as
  a second mode (shared locate/pass) rather than a new tile.
- **Honest limits:** auto locate is approximate — anatomical
  fallback on all 3 stock proof faces, 3/4-turn face ellipse
  lands off-target; manual ellipse adjust is required, not
  optional. Manual tool only. Stock pictures only, local, no
  handler.

#### 4. Face Fix
- **Family:** Photo Adjust.
- **Engine:** `tools/face_fix_tools.py` — one-tap facial refine
  (reel duplicate-layer + transform, automated): classical
  locate (subject mask + passport-mask geometry + skin weight,
  no landmark model), symmetry-axis search, proportion warp,
  mask-limited blend; outside-mask pixels returned exactly.
  Route: Python→native twin (remap+blur+composite, ~3–4 h
  estimate incl. parity).
- **Honest limits:** **manual tool only, never in the passport
  pipeline** (identity document) — hard rule, keep in UI and
  code. No landmarks: axis is photometric, side light/shadow
  shifts it (measured +7 px on one portrait); symmetry
  correction can therefore refine toward a wrong axis.
  Locate on phone needs Finder mask or tap fallback. No
  handler.

#### 9. Lip Color
- **Family:** Photo Adjust.
- **Engine:** `tools/lip_color_tools.py` — auto locate (face
  box + skin-extent frame + mouth-line score) or manual
  ellipse/brush mask; Lab chroma toward shade (8 presets +
  custom), luminance texture preserved, teeth exclusion;
  outside-mask change exactly 0. Route: Python→native twin
  (Kotlin Lab pass, bbox only, ~3–4 h estimate).
- **Honest limits:** auto locate is an initial ellipse —
  beard/stubble widens it (measured), dark lips / profile /
  open mouth untested on real material (teeth exclusion only
  synthetic), pale lips give weak a* signal. Ellipse adjust
  overlay must ship with it. No handler.

#### 11. Portrait Retouch
- **Family:** Photo Adjust; Colour secondary (background
  enhancement/grade stages).
- **Engine:** `tools/portrait_retouch_tools.py` — one pipeline
  combining measured stages in pro order (background enhance,
  face light, skin/detail finish), Natural vs Glam presets.
  Route: Python→native twin per stage; reuse Skin Retouch /
  Enhancer passes where they already exist instead of
  duplicating.
- **Honest limits:** face locate **failed 3/6** stock portraits
  — skin/dark/symmetry stages silently skipped there; in-app
  it must say when a stage was skipped and offer face-box tap
  fallback, never present a partial pipeline as full retouch.
  Glam is strong by design; Natural is the identity-safe
  preset (default). Other pictures only, no handler.

#### 13. Studio Preset
- **Family:** Photo Adjust (refined from placement audit's
  Colour grouping: it is a one-tap portrait preset on a photo
  layer; Colour secondary if a video-clip variant is built).
- **Engine:** `tools/studio_preset_tools.py` —
  `apply_studio_preset`: black-guard dehaze + tone stages,
  strength scales all stages, 0 = identity. Adapted from a
  checked classical HTML enhancer's two ideas, own
  implementation, no copied code. Route: Python→native twin
  (Kotlin) + one-tap tile; could also land as a Develop
  profile if parity allows — decide at wiring, one home only.
- **Honest limits:** dehaze at high strength still halos at
  hard sky/tree edges (preset's gentle default does not);
  strength slider must expose that trade-off. Manual photo
  tool only — never auto-apply in passport/identity flow.
  Toolbox + proof only, no handler.

#### 26. Enhancer — already wired (verify, don't re-tile)
- **Family:** Photo Adjust (current tile, dock case 1);
  Colour secondary for clip use.
- **Engine:** native + bundled ONNX — `main.dart`
  `_photoOpenEnhancer`, `_enhancerModelPath` decodes
  `custom_quality_enhancer.onnx` (MobileEnhanceNet, ~3.94 MB
  decoded) to cache; settings ride the `mobile_video_pro`
  photo-composite pass (`photo_composite.dart` `enhancer`
  map). This is the Enhancer inside the live 49.
- **Honest limits:** decode failure is caught as "no enhancer"
  — UI must show that state, not a silent no-op. This is
  **not** Super Enhancer: Super versions remain brain-gated,
  not counted, and must not be claimed from this tile.
  Remaining work is device proof (Oppo) + failure-state UI,
  not wiring.

### Photo Mask

#### 5. Hair Masking
- **Family:** Photo Mask; Overlay secondary via Cutout (same
  alpha, video surface).
- **Engine:** `tools/hair_mask_tools.py` — reel-exact
  Photoshop flow: lasso/Select Subject → Select and Mask views
  (red overlay, On Black/White/Layers, B&W) → Refine Edge
  brush → band matting with colour propagation. Route:
  Python→native twin + brain-gated initial alpha (Finder);
  GrabCut is the classical stand-in.
- **Honest limits:** refine brush cannot regrow hair far
  outside the band and invents no strands beyond the initial
  alpha — initial-mask quality caps the result. Hair/ears part
  brains are still training/gated; do not claim brain-quality
  hair until that gate passes on real pictures. No handler.

#### 10. Mask Edge Refine
- **Family:** Photo Mask (refined from placement audit's
  Effects/Overlay grouping: it is the shared edge panel for
  every mask — Mask Brush, Selection Modify, Cutout, Hair);
  Overlay secondary where Cutout consumes it.
- **Engine:** `tools/mask_edge_refine_tools.py` — feather,
  contrast, smooth contour, shift edge, clean black/white,
  combine/invert, brush/lasso/box alpha, decontamination,
  RGBA + composite export. Classical own code, no ML/API.
  Route: Python→native twin as shared mask-panel controls,
  not a standalone destination screen.
- **Honest limits:** in-app today there is only a "Mask edge"
  slider/channel (Overlay FX / Keyframes) and photo Selection
  Modify feather + contract/expand — that is a subset, not
  this panel; do not claim Mask Edge Refine from the slider.
  Edge refine cannot fix a wrong mask, only its boundary.
  Local only, other pictures, no handler for the full panel.

#### 16. White Edge Remover
- **Family:** Photo Mask (refined as above); Overlay secondary
  via Cutout fringe cleanup.
- **Engine:** `tools/white_edge_tools.py` — reel mode exact
  (Select Pixels → Smooth 23 → layer mask → minimum) plus pro
  `defringe_pro`: fringe colour/width estimate, interior
  colour propagation, decontamination capped ±60, identity
  gate so a clean cutout is untouched. Route: Python→native
  twin, offered inside Mask Edge Refine / Cutout, not a
  separate dead-end tile.
- **Honest limits:** residual gate trusts the alpha estimate
  only where the pixel lies on the foreground↔white line;
  off-line fringe colours are left alone by design. Clean
  cutouts measure fringe width ≤~3 (alpha blur only) and must
  stay bit-identical — regression-test that at wiring. Local
  only, no handler (one unrelated "white edge" comment in
  `main.dart`).

#### 25. Eraser — Background Eraser wired; object eraser gated
- **Family:** Photo Mask (current Background Eraser tile, dock
  case 2); Effects secondary for video object removal (with
  Fill as its partner).
- **Engine:** wired path — `main.dart` `_photoOpenBgErase`,
  sample-point tap, settings ride the native photo-composite
  pass (`photo_composite.dart` `bgErase` map); Python
  reference `tools/bg_eraser_tools.py` (colour-keyed alpha
  recovery + foreground decontamination for transparent
  objects, discontiguous default, contiguous option).
- **Honest limits:** Background Eraser erases by sampled
  background colour — it is **not** the AI ObjectErase brain,
  which remains gated/not counted (`VYDRA_TOOL_COUNT`).
  Similar-coloured foreground will be eaten; tolerance +
  contiguous mode are the controls, and UI copy must not
  promise "remove any object". Video object removal still
  needs Erase brain gate + Fill wiring. Remaining work:
  device proof + honest copy, not a new tile.

### Photo Text

#### 2. Cylinder Text
- **Family:** Photo Text (Design canvas text effect);
  Text secondary only for a future clip variant.
- **Engine:** Dart-ready — `app/lib/cylinder_text_layer.dart`
  (strip texture, integer repeats + solved tracking,
  `Canvas.drawVertices` mesh, front/back painters for subject
  sandwich) + measured Python twin
  `tools/cylinder_text_tools.py` (analytic cylinder warp, geom
  err max 0.31 px, back text reversed/dimmed, MP4/GIF export
  in Python). `design_space.dart` already serialises a
  `cylinder_text` layer type, but the layer file is **not
  imported** — wiring steps are at its bottom.
- **Honest limits:** mesh chord error ~0.9 px at 96 cols
  (estimate); fragment-shader path is the exact/export-parity
  route once the `.frag` asset is registered. Subject sandwich
  needs a cutout alpha (Finder/GrabCut) — without it, front/
  back occlusion cannot be claimed. Compile gate is first
  Actions build after wiring.

#### 12. Poster Maker
- **Family:** Photo Text (Design canvas); Text secondary.
- **Engine:** `tools/poster_tools.py` — reel-exact Car Poster
  template (hero cover-crop, rounded frame, B&W/blur outside,
  title/signature/spec blocks, dominant-accent + auto-fit
  text) plus other templates; Dart-partial via Design Space
  templates (Car/Portrait/Product/Story/Blank as editable
  layers). Route: port `reel_frame_treatment` (true blur +
  B&W outside frame), `dominant_accent`, `fit_font` to Dart/
  native; parity vs Python (sat outside 0.0 / inside 154.3,
  title contrast 14.4–19.3, render ~1.57 s @1080×1350 VM CPU).
- **Honest limits:** Design stage today approximates the frame
  treatment (dim shadow, not true blur+B&W) and script
  signature font is pending — templates existing ≠ Poster
  Maker wired. Reel frames were not directly measurable from
  accessible material; exact-match is against transcript/
  described steps. No standalone Poster Maker handler.

#### 14. Vanishing Point Paint Text
- **Family:** Photo Text; Text secondary.
- **Engine:** `tools/vanishing_point_tools.py` — marquee cut →
  4-corner plane homography → paste on plane → Blend-If-black
  so paint sits in the road. Dart-partial: `vanish_math.dart`
  + photo Perspective tool already do plane homography
  (stretch/repeat), but not marquee-cut paint text. Route:
  reuse vanish homography, add marquee + plane-corner drag UI
  + Blend-If sliders (verification estimate ~3–4 h).
- **Honest limits:** proof roads are procedural; on a real
  road photo the plane corners are user-drawn, same as the
  reel — no auto plane detection claimed. On light concrete
  the Blend-If split must be dragged higher by the user
  (correct Photoshop behaviour, keep=1.0 default). Local
  proof only, not wired/pushed.

#### 17. Design Space — home entry exists, not a family tile
- **Family:** Photo Text is the closest forced family; in
  reality Design Space is its own studio (bottom nav/dashboard
  entry, shell tab 8) and must stay there — placement audit:
  "Design Space has a home entry, not editor family". Do not
  bury it under Photo or Text.
- **Engine:** Dart, imported — `app/lib/design_space.dart`
  (~1,340 lines): free canvas, image/cutout/text/shape/
  gradient/badge layers, drag+pinch, layers panel, undo/redo
  (60 snapshots), autosave to `Project.designDoc`, canvas
  presets, PNG export at exact canvas pixels, editable
  templates. Portrait rebuild done 21 Dec, PASS locally.
- **Honest limits:** stage/export is Flutter widget render
  (WYSIWYG); native twin for poster frame treatment, Cylinder
  Text import, and Finder cutout alpha are still pending (see
  rows 2/12). Compile + Sheroz Oppo gate owed; local only,
  not pushed as part of this audit.

---

## Wiring order (suggested, no fake tiles at any step)

1. **Dart-ready, smallest risk:** Live Filters + Copy Edit
   (import + Filters-panel rows), Cylinder Text (import into
   Design Space). Each needs CI compile + preview/export
   parity + Oppo eye before its row/tile is visible.
2. **Photo Adjust native twins** (share Skin Retouch /
   composite pass): Dark Circles (as Skin Retouch mode),
   Studio Preset, Lip Color, Face Fix, Portrait Retouch
   (last — locate failure handling required).
3. **Photo Mask shared panel:** Mask Edge Refine controls +
   White Edge Remover inside it, then Hair Masking on top;
   Blend Key extract path reuses the same alpha plumbing.
4. **Colour upgrades of existing entries:** Halftone (upgrade
   clip FX), White Balance Fix (auto + eyedropper beside
   existing sliders), Flare (stills first), Light Strip.
5. **Design completion:** Poster Maker native treatment,
   Vanishing Point Paint Text on vanish homography.
6. **Effects/video passes:** Highlight + Magnifier and Fill
   (both mask/brain dependent — gate on feeding brain),
   then Trim NLE trio: Clean Cut → Multicam → Nested
   Sequences (model change last).
7. **Already wired:** Eraser (Background) + Enhancer — device
   proof and honest UI copy only; ObjectErase/Super Enhancer
   stay gated and unclaimed until their brains pass.

## Cross-cutting honest limits

- 22 local tools + Live Filters + Copy Edit have **no in-app
  handler** today (verified by name search in `main.dart`;
  near-name hits — Halftone clip FX, Mask edge slider,
  Perspective, Design templates, Copy/Paste settings — are
  subsets/neighbours, explicitly not the tool).
- Every Python engine is classical own code, no ML/API, proven
  on other/stock pictures or synthetic ground truth on the VM.
  None is proven on Sheroz's Oppo; none is pushed by this audit.
- Brain-dependent rows (Hair Masking, Highlight + Magnifier,
  Fill/ObjectErase, Super Enhancer, Live Filters spatial
  kinds, Cylinder/Poster cutout sandwich) inherit their
  brain's gate: Finder/Tracker/Erase/Super versions that have
  not passed real-material gates must not be presented as
  product quality, and classical fallbacks must be labelled.
- Identity safety: Face Fix, Studio Preset, Portrait Retouch
  and Dark Circles are manual photo tools, never part of the
  passport pipeline.
- Tool count stays 71: Live Filters and Copy Edit live inside
  Colour > Filters with no new tile; Dark Circles as a Skin
  Retouch mode and White Edge inside Mask Edge Refine follow
  the same no-new-tile logic unless Sheroz reopens the count.
