import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Sheroz 2026-12-27: Add Shape picker is only shapes,
/// no names — a compact square semi-panel anchored above
/// the mother panel, not a big rounded dialog.
void main() {
  final String main = File('lib/main.dart').readAsStringSync();
  final int start = main.indexOf('Future<void> _photoAddShapeLayer()');
  final String picker =
      main.substring(start, main.indexOf('if (kind == null)', start));

  test('shape picker: icons only, no dialog, no names', () {
    expect(picker, isNot(contains('SimpleDialog')));
    expect(picker, isNot(contains("Text('Add shape')")));
    expect(picker, isNot(contains('Text(label)')));
    // All 7 shapes still offered.
    for (final String kind in <String>[
      "'rect'",
      "'rrect'",
      "'ellipse'",
      "'line'",
      "'triangle'",
      "'star'",
      "'polygon'",
    ]) {
      expect(picker, contains(kind));
    }
  });

  test('shape picker: square compact panel above mother bar', () {
    expect(picker, contains('Alignment.bottomCenter'));
    expect(picker, contains('vydraPanelDecoration()'));
    expect(picker, contains('borderRadius: BorderRadius.zero'));
    expect(picker, contains('height: 44'));
  });
}
