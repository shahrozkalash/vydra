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
