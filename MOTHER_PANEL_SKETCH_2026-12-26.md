# Mother panel — Sheroz's sketch (2026-12-26)

Sketch photo: `workspace/user/files/1000270938_6_3n7w.jpg`
("Consider these is our Panel… do these to whole panel").

## What the sketch says

- The panel shows **mother tools** (category icons in one
  horizontal bar).
- Tap a mother → the **other mothers hide**, that mother's
  own **child tools** show in the panel, with the mother
  icon **pinned at the left**, separated by a divider.
- Tap the pinned mother again → its children hide and the
  panel goes back to **all mother tools**.
- "Do this to whole panel" — every mother/category, every
  editor that has this panel.

## How it is implemented

- **Video editor** (`_buildNxFamilyBar`, app/lib/main.dart):
  mothers Trim / Text / Overlay / Effects / Audio / Colour /
  More. Open state is one row: pinned mother (58dp, selected
  style) | divider | scrolling child tools
  (`_nxFamilyTools`, wiring unchanged). The old chip + X
  header row is gone. Bar height is 78 in both states, so
  the fixed-height preview and timeline never move.
  Families opened from inside More (Media, AI Studio) pin
  the same way.
- **Photo editor** (`_buildNavBar` + `_photoFamilyOpen`):
  mothers Layers / Adjust / Mask / Text / Canvas / Export.
  The separate tools strip above the bar is merged into the
  bar: open state = pinned mother (60dp) | divider |
  scrolling children (`_photoStripTiles`, wiring unchanged,
  family-chip pills removed later that night —
  child rows show tools only, no blue divider pills). Bar height constant (80 + padding =
  92 clearance), so the preview never shrinks; the space
  the old strip used goes back to the stage/panel.
  Export is a direct mother — its surface is the export
  card, so it has no child row and tapping it keeps the
  mothers visible. Tapping the pinned mother also closes
  any open child panel.
- **Design Space** (`_panelShell`, app/lib/design_space.dart):
  opening Templates/Canvas/Layers/Edit already hid the
  whole tool row; the mother icon is now pinned at the
  panel header's left behind a divider, and tapping it
  (or X) brings the tool row back. Its tools are direct
  actions (add text/shape/…), not categories, so no
  invented grouping was added.
- **Audio Studio**: not changed. It is a DAW — the bottom
  inspector tabs (Clip/Mixer/Effects/Master) are control
  panels, not a mother/child tool bar, and hiding them
  would shrink the lanes when opened. Flagged for Sheroz
  if he wants the same treatment there.

## Rules kept

Portrait only, preview never shrinks (constant bar heights),
Lightroom palette untouched, every tool named, reachable in
≤2 taps (mother → child), no fake tiles, nothing moved into
More. Tool actions/wiring unchanged — only panel navigation.
180ms fade between mothers and children.

## Verification

No Flutter/Dart on the VM (Java TCP blocked), so: source
tests `app/test/mother_panel_test.dart` (new) and
`app/test/photo_strip_layout_test.dart` (updated), brace/
paren balance, full diff review. CI compile + Sheroz's Oppo
eye are the remaining gates. Not pushed.

## Second sketch — ONE BOX (2026-12-26 night)

Photo: `workspace/user/files/1000270947_8_eos6.jpg`
("Still it's like these — I don't want 2 box. It should
be like this 1 box… exactly like for all mother tools").

What was still 2 boxes: tapping a child tool opened its
control panel as a separate rounded card (own border,
margins, drag handle) stacked above the mother bar.
Fixed everywhere the panel opens (Video, Photo,
Inspector, panel slot): the panel now sits flush on the
mother bar, shares the bar gradient, square corners, no
margins, no drag handle, and the bar drops its top
border — panel + pinned mother | divider | child tools
are one single box, mother row at its bottom.
Design: panel already replaced the tool row (one box);
pinned mother moved to the panel's bottom row to match.
Audio Studio: inspector tabs + body are already one
container; toolbar row above lanes is transparent, not
a box — unchanged.

## Album regression — classic tabs are mothers too (2026-12-27)

Photo: `workspace/user/files/1000270955_13_ya2h.jpg`
("U again moved to the old design double tool penal. Y").
Root cause: a photo project with NO layer document yet
(Album / Import photo state) is not `_photoMode`, so it
fell back to classic tabs (Edit/Color/Effects/Audio/AI
Studio/Export) with the old unnamed icon strip stacked
above the mothers. The mother bar only opened children
in photo mode.
Fix: every surface on the nav bar is a mother panel —
children open in the bar for classic tabs too, the
separate tools strip renders on no surface, child tiles
always named (`alwaysLabel` default true), tap pinned
mother closes children + panels and mothers return.
Design panel corners squared. App 7b13f9a, web 9e0b181.

## Album double panel, second report — strip deleted + cache-bust (2026-12-27)

Photo: `workspace/user/files/1000270956_14_dxf6.jpg`
("Nothing changed, same again"): a strip row with a
single Import (upload) tile above mothers
Edit/Color/Effects/Audio/AI Studio/Export.
Root cause, two parts: (1) that strip was
`_buildToolsStrip` rendering `_stripTiles()` for the
Edit tab of a photo project (Trim/Split/etc. are
video-gated, leaving only Import) — in the previous
build it was merely gated off (`tabDockWanted=false`),
and (2) GitHub Pages serves `main.dart.js` with
`max-age=600` and the bootstrap only cache-busted
itself, so Sheroz's phone kept running the previous
build for minutes after the deploy.
Fix: `_buildToolsStrip` widget DELETED entirely (and
the dead `tabDockWanted` gate) — it cannot render in
any state; default state is mothers only in one box
(`_photoFamilyOpen=false`, `_nxFamily=null`); tap a
mother → pinned mother | divider | named children in
the same bar; tap pinned mother → mothers return.
Web: `flutter_bootstrap.js` now cache-busts
`mainJsPath` per load and `index.html` carries
no-cache metas, so a deploy is visible immediately.
Audit (default state, stacked tool rows = 1): Album/
import classic tabs 1 (mothers), Photo workspace 1,
Video portrait 1 (family mothers; timeline is not a
tool row), Design 1 (tool row replaced by panel),
Audio Studio 1 container, Export direct mother.
