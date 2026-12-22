# Tool placement audit — Sheroz rule 2026-12-22
"Add ALL tools under their main tool/family, none hidden/missing."

## Fixed this round (portrait family row)
- Trim: Split, Speed, Delete, Duplicate, Freeze, Replace,
  Trim, + Transition (was buried in More), + Import.
- Text: Text, Add Text, Captions.
- Overlay: Overlays, + Stickers (was More), Shapes,
  Particles, + Chroma Key, + Split Screen, + Overlay FX,
  + Cutout (were only in Effects tab), Import.
- Effects: Auto Follow, 3D Track, Overlays, Animation,
  Keyframes, Nulls, Camera, Shapes, Cutout, Particles,
  Chroma Key, Overlay FX, Clip FX, Split Screen (tab strip).
- Audio: + Extract audio (was timeline bar only), Audio
  Tools, Volume Envelope, Beat Grid, Beat Pump, DJ Blend,
  Audio Split, Voice Enhance, Noise Reduce.
- Colour: + Filters/Looks (was More), Adjust, Auto Grade,
  Reset, Clarity & Sharpen (Effects tabs: Texture/Clarity/
  Dehaze/Vignette/Grain/Glow + Detail), Perspective,
  Motion Blur, LockSteady, Mask Blur, Color Scopes,
  Color Tools, Smart Continuity.
- More: Media, AI Studio, Inspector, Export, Aspect,
  Add Track, Zoom In, Fit, Project, Settings only
  (project-level, no editing tool hidden here now).
- Photo workspace tabs: Layers/Adjust/Mask/Text/Canvas/
  Export with their tools; adjustment now also Texture/
  Clarity/Dehaze/Vignette/Grain/Glow.

## Still missing in-app (honest, no fake tiles)
22 built local tools (VYDRA_TOOL_COUNT_2026-12-21.md) have no
in-app handler yet, so they cannot be tiled honestly until
wired. Their home family when wired:
- Colour: White Balance Fix, Studio Preset, Halftone, Flare
- Effects/Overlay: Blend Key, Light Strip, Fill, Mask Edge
  Refine, White Edge Remover
- Text/Design: Cylinder Text, Vanishing Point Paint Text,
  Highlight + Magnifier, Poster Maker, Design Space
  (Design Space has a home entry, not editor family)
- Photo/Adjust: Dark Circles, Face Fix, Hair Masking,
  Lip Color, Portrait Retouch
- Trim/Edit: Clean Cut, Multicam, Nested Sequences
- Live Filters + Copy Edit (Dart files exist, panel wiring
  pending): home = Colour > Filters.
Wiring these is the next round; tiling them before wiring
would be fake tiles, which Sheroz banned.
