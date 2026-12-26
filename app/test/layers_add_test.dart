import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Sheroz 2026-12-27: Layers panel showed a duplicated,
/// clipped "Layers" title, and adding multiple layers
/// looked like it did nothing. One header (the panel
/// shell's), multi-photo picker, and every Add opens the
/// Layers stack with feedback so the new layer is seen.
void main() {
  final String main = File('lib/main.dart').readAsStringSync();
  final String web =
      File('lib/web_media_web.dart').readAsStringSync();
  final String settings =
      File('lib/app_settings.dart').readAsStringSync();

  test('photo panels use bare shell (no duplicate title)', () {
    expect(main, contains('bool bare = false'));
    expect('bare: true'.allMatches(main).length,
        greaterThanOrEqualTo(20));
    final int layers = main.indexOf('Widget _buildLayersPanel()');
    final String slice = main.substring(layers, layers + 600);
    expect(slice, contains('bare: true'));
  });

  test('add photo: multiple files, each a layer', () {
    expect(main, contains('_pickStoredPaths'));
    expect(main, contains('multiple: true'));
    expect(main, contains('pickMultiImage'));
    expect(main, contains('for (final String path in pickedPaths)'));
  });

  test('add photo/text/shape/solid show the layers stack', () {
    expect('showLayers: true'.allMatches(main).length, 4);
    expect(main, contains("_photoPanel = 'layers'"));
    expect(main, contains('layer added'));
    // No silent failure when there is no document.
    expect(main, contains('Open a photo first, then add layers'));
    expect(main, contains('That photo could not be added'));
  });

  test('layer ids unique even in a fast loop', () {
    expect(main, contains('_photoLayerSeq++'));
  });

  test('semi-panels: thinner, small icons, square corners', () {
    final String theme = File('lib/theme.dart').readAsStringSync();
    expect(theme, contains('Semi-panels are square'));
    expect('BorderRadius.zero'.allMatches(main).length,
        greaterThan(80));
    final int row = main.indexOf('Widget _buildLayerRow');
    final String slice = main.substring(row, row + 2600);
    expect(slice, contains('bottom: 1'));
    expect(slice, contains('VisualDensity.compact'));
    expect(main, contains('const double size = 16'));
  });

  test('layers header removed, rows thinner (Sheroz 2026-12-27)', () {
    // No header row at all for Layers; close via pinned mother.
    expect(main, contains("hideHeader: active.id == 'photo-layers'"));
    expect(main, contains('this.hideHeader = false'));
    expect(main, contains('if (!widget.hideHeader)'));
    expect(main, isNot(contains('compactHeader')));
    expect(main, contains('compactBare: true'));
    final int row = main.indexOf('Widget _buildLayerRow');
    final String slice = main.substring(row, row + 3200);
    expect(slice, contains('minWidth: 18, minHeight: 18'));
    expect(slice, isNot(contains('minWidth: 32, minHeight: 32')));
  });

  test('layers full width, rows shorter in length', () {
    // Sheroz correction: NOT narrower by width.
    // Full width panel; single-line compact rows.
    expect(main, isNot(contains("photo-layers' ? 0.72")));
    final int row = main.indexOf('Widget _buildLayerRow');
    final String slice = main.substring(row, row + 3200);
    expect(slice, contains('Text.rich'));
    expect(slice, contains('maxLines: 1'));
    // Hard 24dp row height, zero vertical padding.
    expect(slice, contains('height: 24'));
    expect(slice, contains('maxHeight: 18'));
    expect(main, contains('padding: EdgeInsets.zero,\n            shrinkWrap: true'));
    expect(slice, isNot(contains('crossAxisAlignment')));
  });

  test('develop row small text, thinner (Sheroz 2026-12-27)', () {
    final int chip = main.indexOf('Widget _developChip');
    final String slice = main.substring(chip, chip + 3400);
    expect(slice, contains('horizontal: 7, vertical: 2'));
    expect(slice, contains('fontSize: 10'));
    // 5 options: menu-style dark blurry glass
    // (Sheroz: strong glass only for shapes, undo
    // these) — surfaceRaised 0.55/0.72, blur 18,
    // white border 0.18, radius 8.
    expect(slice, contains('BorderRadius.circular(8)'));
    expect(slice, contains('selected ? 0.72 : 0.55'));
    expect(slice, contains('Colors.white.withValues(alpha: 0.18)'));
    expect(slice, contains('sigmaX: 18'));
    expect(slice, isNot(contains('selected ? 0.30 : 0.22')));
    expect(slice, isNot(contains('Color(0xFFDCEAF7)')));
    expect(slice, isNot(contains('Color(0xFFF2F8FF)')));
    expect(slice, contains('BackdropFilter'));
    final int bar = main.indexOf('Widget _buildPhotoDevelopBar');
    final String barSlice = main.substring(bar, bar + 1400);
    expect(barSlice, contains('fromLTRB(8, 2, 8, 2)'));
    expect('glass: true'.allMatches(barSlice).length, 5);
  });

  test('layer 3-dots menu is BIG blurry glass, curved edges '
      '(Sheroz 2026-12-27)', () {
    final int row = main.indexOf('Widget _buildLayerRow');
    final String slice = main.substring(row, row + 9000);
    expect(slice, contains('_showPhotoLayerGlassMenu'));
    expect(slice, contains('BackdropFilter'));
    expect(slice, contains('ui.ImageFilter.blur'));
    expect(slice, contains('BorderRadius.circular(16)'));
    expect(slice, contains('withValues(alpha: 0.55)'));
    expect(slice, contains('width: 220'));
    expect(slice, contains('height: 40'));
    // Opens DOWNWARD below the ⋮ button, never upward.
    expect(slice,
        contains('top = origin.dy + box.size.height + 4'));
    expect(slice, isNot(contains('origin.dy - menuHeight')));
    expect(slice, contains('SingleChildScrollView'));
    // Layer rows: menu-style dark blurry glass
    // (strong glass only for shapes) —
    // surfaceRaised 0.55/0.72, blur 18, border 0.18.
    expect(slice, contains('BorderRadius.circular(10)'));
    expect(slice, contains('selected ? 0.72 : 0.55'));
    expect(slice, contains('Colors.white.withValues(alpha: 0.18)'));
    expect(slice, contains('sigmaX: 18'));
    expect(slice, isNot(contains('Color(0xFFDCEAF7)')));
    expect(slice, isNot(contains('Color(0xFFF2F8FF)')));
    expect(slice, isNot(contains('Color(0xFF10233F)')));
    expect(slice, isNot(contains('Color(0xFF0A1E3C)')));
    expect(slice, contains('fontSize: 14'));
    for (final String label in <String>[
      'Rename', 'Replace image', 'Duplicate',
      'Flip horizontal', 'Flip vertical', 'Delete layer',
    ]) {
      expect(slice, contains(label));
    }
  });

  test('add text inline overlay, no dialog (Sheroz 2026-12-27)', () {
    final int fn = main.indexOf('void _photoAddTextLayer()');
    final String slice = main.substring(fn, fn + 7000);
    // NO dialog route at all: dialog hid the image
    // behind solid grey on web. Inline Stack overlay.
    expect(slice, isNot(contains('showGeneralDialog')));
    expect(slice, isNot(contains('showDialog')));
    expect(slice, isNot(contains('barrierColor')));
    // Glass buttons use BackdropFilter; the field itself has no box.
    expect(main, contains('bool _photoAddTextOpen = false'));
    expect(main, contains('if (_photoAddTextOpen) _buildPhotoAddTextOverlay()'));
    expect(main, contains('resizeToAvoidBottomInset: false'));
    expect(slice, contains("hintText: 'Type the text'"));
    expect(slice, contains("Text('Cancel'"));
    expect(slice, contains("Text('Add'"));
    // 2 separate SMALL buttons, no shared panel, gap 12:
    // 32dp height, fit-content width (no Expanded),
    // 13pt text, right-aligned near the panel.
    expect(main, contains('const SizedBox(width: 12)'));
    expect(slice, contains('mainAxisAlignment: MainAxisAlignment.end'));
    expect(slice, contains('minimumSize: const Size(0, 32)'));
    expect(slice, contains('fontSize: 13'));
    expect(slice, isNot(contains('Expanded(')));
    expect(slice, isNot(contains('alpha: 0.85),\n                borderRadius')));
    expect(slice, contains('top: size.height * 0.22'));
    expect(slice,
        contains('bottom: keyboard > 0 ? keyboard + 8 : 100'));
    // No box: only the sentence over the image.
    expect(slice, contains('filled: false'));
    expect(slice, contains('border: InputBorder.none'));
    expect(slice, contains('enabledBorder: InputBorder.none'));
    expect(slice, contains('focusedBorder: InputBorder.none'));
    expect(slice, contains('autofocus: true'));
    expect(slice, isNot(contains('AlertDialog')));
    // Leaving for another tool/mother closes it;
    // shape/solid/text mutually exclusive.
    expect(main, contains('_dismissPhotoAddTextIfOpen'));
    expect(main, contains('void _onTabSelected(int index) {\n    _dismissPhotoAddTextIfOpen();'));
    expect(main, contains('void _togglePhotoPanel(String panel) {\n    _dismissPhotoAddTextIfOpen();'));
  });

  test('add shape strong glass strip, no dark boxes '
      '(Sheroz 2026-12-27)', () {
    final int fn = main.indexOf('Future<void> _photoAddShapeLayer');
    final String slice = main.substring(fn, fn + 4200);
    expect(slice, contains('BorderRadius.circular(20)'));
    expect(slice, contains('BackdropFilter'));
    expect(slice, contains('sigmaX: 28'));
    expect(slice, contains('Colors.white.withValues(alpha: 0.22)'));
    expect(slice, contains('Colors.white.withValues(alpha: 0.38)'));
    expect(slice, contains('barrierColor: Colors.transparent'));
    expect(slice, isNot(contains('vydraPanelDecoration()')));
    expect(slice, isNot(contains('color: VydraColors.surface,')));
    expect(slice, isNot(contains('BorderRadius.zero')));
  });

  test('solid colour is a glass strip of circles, no dialog '
      '(Sheroz sketch 2026-12-27)', () {
    final int fn = main.indexOf('Future<void> _photoAddSolidLayer');
    final String slice = main.substring(fn, fn + 4200);
    expect(slice, contains('showGeneralDialog<int>'));
    expect(slice, contains('Axis.horizontal'));
    expect(slice, contains('BoxShape.circle'));
    expect(slice, contains('BorderRadius.circular(20)'));
    expect(slice, contains('BackdropFilter'));
    expect(slice, isNot(contains('AlertDialog')));
    expect(slice, isNot(contains("'Solid colour'")));
    expect(slice, isNot(contains("'Cancel'")));
    expect(slice, contains('0xFF3366CC'));
    expect(slice, contains('0xFF9E9E9E'));
  });

  test('double exposure description once only, 5s, persisted '
      '(Sheroz 2026-12-27)', () {
    final int fn = main.indexOf('Widget _buildDoubleExposurePanel()');
    final String slice = main.substring(fn, fn + 4500);
    expect(main, contains('_armDoubleExposureHint()'));
    expect(slice, contains('if (_doubleExposureHintVisible)'));
    expect(slice, contains("title: 'Double Exposure'"));
    expect(main,
        contains('Timer(const Duration(seconds: 5)'));
    expect(settings, contains('doubleExposureHintSeen'));
    expect(settings, contains('markDoubleExposureHintSeen'));
    // Three small buttons in a row + Strength beside.
    expect(slice, contains("'Add another'"));
    expect(slice, contains("'Fit to canvas'"));
    expect(slice, contains("'Mask brush'"));
    expect(slice, contains("'Strength'"));
    expect(slice, contains('minimumSize: const Size(0, 32)'));
  });

  test('web picker cancel race hardened', () {
    expect(web, contains('milliseconds: 2000'));
  });
}
