import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Sheroz's sketch, 2026-12-26 (mother panel): the panel
/// shows mother tools; tapping a mother hides the other
/// mothers and shows only its child tools, mother pinned
/// at the left behind a divider; tapping the pinned
/// mother again brings all mothers back. Whole panel:
/// video family bar + photo tab bar (+ Design panel
/// header pinned icon).
void main() {
  final String main = File('lib/main.dart').readAsStringSync();
  final String design =
      File('lib/design_space.dart').readAsStringSync();

  test('video: mothers row and pinned-mother children row', () {
    expect(main, contains("ValueKey<String>('nx-mothers')"));
    expect(main, contains("'nx-children-\$family'"));
    // Pinned mother is the same family item, tap toggles.
    expect(main, contains('width: 58'));
    expect(main, contains('children: _nxFamilyTools(family)'));
    // No old chip+X header row above the children.
    expect(main, isNot(contains("'Close family'")));
  });

  test('video: bar height constant in both states', () {
    final int bar = main.indexOf('Widget _buildNxFamilyBar()');
    final String slice = main.substring(bar, bar + 4200);
    expect('height: 78'.allMatches(slice).length, 2);
  });

  test('photo: mothers <-> pinned mother + children', () {
    expect(main, contains("ValueKey<String>('photo-mothers')"));
    expect(main, contains("'photo-children-\$_tab'"));
    expect(main, contains('children: _stripTiles()'));
    expect(main, contains('bool _photoFamilyOpen = false'));
    // Separate strip widget DELETED, not gated
    // (2026-12-27 Album regression, second report:
    // single Import tile strip above mothers — the
    // widget must not exist to render in any state).
    expect(main, isNot(contains('_buildToolsStrip')));
    expect(main, isNot(contains('tabDockWanted')));
  });

  test('photo: tap mother opens, tap pinned mother closes', () {
    expect(main, contains('_photoFamilyOpen = index != 5'));
    expect(main, contains('_photoFamilyOpen = false'));
    expect(main, contains('_photoFamilyOpen = true'));
  });

  test('photo: bar height constant, preview never shrinks', () {
    final int bar = main.indexOf('Widget _buildNavBar()');
    final String slice = main.substring(bar, bar + 4400);
    expect('height: 80'.allMatches(slice).length, 2);
    expect(main, contains('const SizedBox(height: 92)'));
  });

  test('design: pinned mother icon returns to tool row', () {
    expect(design, contains('Icons.layers_outlined'));
    expect(design, contains('Bottom row of the one box'));
  });

  // Second sketch (2026-12-26): "I don't want 2 box. It
  // should be like this 1 box." An open tool panel must
  // merge flush into the mother bar — one surface, no
  // rounded card floating above a separate bar.
  test('one box: panel merges flush into mother bar', () {
    // All panel shells in the portrait editors are one-box.
    expect('oneBox: true'.allMatches(main).length, 4);
    expect(main, contains('final bool oneBox;'));
    // No margin padding around the open panel any more.
    expect(main, isNot(contains('EdgeInsets.fromLTRB(10, 4, 10, 4)')));
    expect(main, isNot(contains('EdgeInsets.fromLTRB(8, 6, 8, 2)')));
    // Bar drops its top border when a panel sits on it.
    expect('panelAbove'.allMatches(main).length,
        greaterThanOrEqualTo(4));
    // One-box shell: bar gradient, square corners, no handle.
    expect(main, contains('gradient: VydraColors.barGradient'));
    expect(main, contains('if (!widget.oneBox)'));
  });

  // 2026-12-27 Album regression: a photo project with no
  // layer document yet (Import photo state) fell back to
  // classic tabs + unnamed icon strip above the mothers.
  // Classic tabs are mothers too, on every surface.
  test('album/import classic tabs are mothers too', () {
    expect(
        main,
        contains(
            'final bool childrenOpen = _photoFamilyOpen && _tab != 5;'));
    expect(
        main,
        isNot(contains(
            '_photoMode && _photoFamilyOpen && _tab != 5')));
    expect(main, contains('if (index == _tab && index != 5)'));
    // Child tools always named, never unnamed icons.
    expect(main, contains('this.alwaysLabel = true'));
    // Design panel square corners.
    expect(design, isNot(contains('Radius.circular(20)')));
  });

  // Default state = mothers only, ONE stacked tool row,
  // on every surface (2026-12-27 audit): photo/classic
  // family closed, video family null, no strip widget.
  test('default state: one tool row everywhere', () {
    expect(main, contains('bool _photoFamilyOpen = false;'));
    expect(main, contains('String? _nxFamily;'));
    expect(main, isNot(contains('_buildToolsStrip')));
    // Web cache-bust: fresh bundle every load, so a
    // deploy can never look like "nothing changed".
    final String bootstrap =
        File('web/flutter_bootstrap.js').readAsStringSync();
    expect(bootstrap, contains('mainJsPath'));
    expect(bootstrap, contains('Date.now()'));
  });
}
