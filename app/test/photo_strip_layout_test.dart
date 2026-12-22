import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Sheroz 2026-12-22 screenshot: 18 Adjust tiles squeezed
/// into one fixed Row truncated every label ("Add Rec Lay
/// Aut..."). The photo strip must scroll at full tile
/// width with family chips dividing the groups.
void main() {
  final String main =
      File('lib/main.dart').readAsStringSync();

  test('photo strip scrolls, never squeezes tiles', () {
    expect(main, contains('height: _photoMode ? 96 : 56'));
    expect(main, isNot(contains('Expanded(child: tile)')));
  });

  test('Adjust families are chips in order', () {
    final int adjust = main.indexOf("_stripFamilyChip('Adjust')");
    final int face = main.indexOf("_stripFamilyChip('Face')");
    final int colour =
        main.lastIndexOf("_stripFamilyChip('Colour')");
    final int effects =
        main.lastIndexOf("_stripFamilyChip('Effects')");
    expect(adjust, greaterThan(0));
    expect(face, greaterThan(adjust));
    expect(colour, greaterThan(face));
    expect(effects, greaterThan(colour));
  });

  test('labelled tiles are wide and readable', () {
    expect(main, contains('width: widget.alwaysLabel ? 78 : 52'));
    expect(main,
        contains('fontSize: widget.alwaysLabel ? 11.5 : 10'));
  });
}
