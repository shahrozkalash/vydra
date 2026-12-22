# Vydra Home compact — 2026-12-22

Sheroz: "Make it a bit compact" (home screenshot). Same design/colors/order,
smaller cards/padding/text, Recent Projects visible sooner. Local only, not pushed.

## Changes (`app/lib/main.dart`, Home + shell nav only)
- Header: logo 32→28, wordmark 20→18, STUDIO 9→8, Trial pill padding/font down,
  gear 34→30.
- Hero: greeting 13→12, headline 24→20 (height 1.15→1.1), gap 14→9,
  New Project uses new `PrimaryFilledButton(compact: true)` — padding
  vertical 14→10, font 16→14.5, icon 18→16; other buttons unchanged.
- Studio cards (Video/Photo/Design/Audio/AI Studio): margin 10→7, radius 14→12,
  ListTile dense + visualDensity vertical −2, contentPadding 12×2,
  icon chip 40→34, icon 19, title 15→14, subtitle 12→11, chevron 20.
- Page: padding (8,14,8,16)→(10,10,10,12); gaps 16→10, 14→10, 22→12;
  Recent Projects head 18→16, icon 19→17, See All shrink-wrapped.
- Recent cards: new `_ProjectCard(compact: true)` on Home only — thumb
  124×70→104×58, padding 10→8, margin 12→8, name 16→14.5, meta 11.5→11,
  play 40→34, popup 32. Other lists keep the roomier card.
- Bottom shell nav: item padding 7→5, icon 21→19, label 10.5→10,
  bar padding (6,5,6,7)→(6,4,6,5).

## Estimated saving
~85dp above the Recent Projects heading (header/gaps/hero ~25dp + five
cards ~55dp), ~20dp per recent card, ~7dp bottom nav. Estimate from the
size deltas; ListTile exact height is device/font dependent.

## Proof
`photo_proofs/home_compact_2026_12_22/proof_grid.png` — Sheroz's screenshot
beside a mock rendered at the new proportions (mock, not a device render).
One full recent card fits above the nav in the mock where before only the
heading showed.

Correction 2026-12-22 (Sheroz: "It effected the icons keep them same but
small"): the first mock drew approximated icons (square/grid/blocks/single
star), changing the design. App code never changed icons — cards stay
movie_outlined / image_outlined / dashboard_customize_outlined /
music_note_outlined / auto_awesome, nav stays home_outlined /
movie_outlined / image_outlined / dashboard_customize_outlined /
audiotrack / auto_awesome, only sizes shrank (chip 40→34, icon 19, nav
21→19). Proof rebuilt by
`tools/home_compact_proof_fix_2026_12_22.py`: exact icon crops from
Sheroz's screenshot pasted smaller into the compact mock.

## Verification
Brace/paren/bracket balance OK. No Dart/Flutter compiler on this VM —
compile owed CI + Sheroz Oppo/browser eye. Not pushed.

Alignment correction 2026-12-22 (Sheroz: "Now it looks like they are
moved from their place, watch the design too"): the compact pass had
shifted columns (page horizontal padding 8->10, tile contentPadding
16->12 + minLeadingWidth 40->34 + titleGap 16->10, logo/gear/folder
shrinking in place). Fixed in code so nothing moves horizontally:
page horizontal padding back to original 8; studio tile keeps
original leading slot 40 / contentPadding 16 / default title gap
with the smaller 34 chip centered in that slot (icon center, title
x, chevron x unchanged); logo 28 centered in original 32 slot;
gear 30 centered in original 34 slot; Recent folder 17 centered in
original 19 slot; nav icons already centered over labels in equal
Expanded slots. Only vertical gaps/density and icon sizes compact.
Proof rebuilt by tools/home_compact_proof_align_2026_12_22.py from
measured original geometry (edges x30..610, chip centers x76,
titles x115, chevrons x558, nav centers 75/173/271/369/467/565)
with dashed alignment guides at identical x in both panels; exact
icon crops, smaller (chip 52->44, logo 48->42, gear 54->46, nav
30->24), Trial pill/gear no overlap, one Recent card fits. Still a
mock, not a device render; compile owed CI + Sheroz eye. Not pushed
by this fix (push round running separately).
