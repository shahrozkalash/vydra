import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Sheroz 2026-12-22 screenshot: 18 Adjust tiles squeezed
/// into one fixed Row truncated every label ("Add Rec Lay
/// Aut..."). The photo strip must scroll at full tile
/// width. Since the mother panel round (2026-12-26
/// sketch) those children scroll inside the bottom
/// mother bar itself, beside the pinned mother. The
/// blue family-chip pills (Adjust/Face/Colour/Effects)
/// were removed the same night: Sheroz asked what the
/// Colour pill in the middle did — it did nothing, it
/// was only a divider. Child rows now show tools only.
void main() {
  final String main =
      File('lib/main.dart').readAsStringSync();

  test('photo children scroll in mother bar, never squeeze', () {
    expect(main, contains('children: _photoStripTiles()'));
    expect(main, contains('scrollDirection: Axis.horizontal'));
    expect(main, isNot(contains('Expanded(child: tile)')));
  });

  test('no family-chip pills in child rows, tools only', () {
    expect(main, isNot(contains('_stripFamilyChip')));
    // Every tool that sat behind a chip is still directly
    // in the row, in the same order.
    final int portrait = main.indexOf("'Portrait Retouch'");
    final int wb = main.indexOf("'White Balance Fix'", portrait);
    final int studio =
        main.indexOf("'Studio Preset'", portrait);
    final int halftone = main.indexOf("'Halftone'", portrait);
    expect(portrait, greaterThan(0));
    expect(wb, greaterThan(portrait));
    expect(studio, greaterThan(wb));
    expect(halftone, greaterThan(studio));
  });

  test('no empty space, slim develop row only', () {
    // Sheroz 2026-12-27: big empty space + stars/Pick/
    // 100%/50%/Proof/dimensions removed; preview fills.
    expect(main, isNot(contains("if (_photoMode && active == null)\n                    const Spacer()")));
    expect(main, contains('constraints.maxHeight - 36'));
    expect(main, isNot(contains("_developChip('Proof'")));
    expect(main, isNot(contains("_developChip('100%'")));
    expect(main, isNot(contains("_developChip('50%'")));
    expect(main, contains("_developChip('Before'"));
    expect(main, contains("_developChip('Fit'"));
  });

  test('labelled tiles are wide and readable', () {
    expect(main, contains('width: widget.alwaysLabel ? 78 : 52'));
    expect(main,
        contains('fontSize: widget.alwaysLabel ? 11.5 : 10'));
  });
}
