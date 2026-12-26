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
    expect(main, contains('children: _photoStripTiles()'));
    expect(main, contains('bool _photoFamilyOpen = false'));
    // Separate strip no longer renders for photo.
    expect(main, contains('!_photoMode;'));
  });

  test('photo: tap mother opens, tap pinned mother closes', () {
    expect(main, contains('_photoFamilyOpen = index != 5'));
    expect(main, contains('_photoFamilyOpen = false'));
    expect(main, contains('_photoFamilyOpen = true'));
  });

  test('photo: bar height constant, preview never shrinks', () {
    final int bar = main.indexOf('Widget _buildNavBar()');
    final String slice = main.substring(bar, bar + 3400);
    expect('height: 80'.allMatches(slice).length, 2);
    expect(main, contains('const SizedBox(height: 92)'));
  });

  test('design: pinned mother icon returns to tool row', () {
    expect(design, contains("'Back to tools'"));
    expect(design, contains('Icons.layers_outlined'));
  });
}
