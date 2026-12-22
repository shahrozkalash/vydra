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
beside a mock rendered at the new proportions (mock, not a device render;
icons are approximations). One full recent card fits above the nav in the
mock where before only the heading showed.

## Verification
Brace/paren/bracket balance OK. No Dart/Flutter compiler on this VM —
compile owed CI + Sheroz Oppo/browser eye. Not pushed.
