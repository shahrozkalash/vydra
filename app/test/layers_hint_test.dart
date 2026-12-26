import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Sheroz 2026-12-27: Layers hint text shows only once,
/// for 5 seconds, on the first Layers open — then never again.
void main() {
  final String main = File('lib/main.dart').readAsStringSync();
  final String settings =
      File('lib/app_settings.dart').readAsStringSync();

  test('layers hint: gated by persisted seen flag', () {
    expect(settings, contains('bool layersHintSeen = false;'));
    expect(settings, contains("'layersHintSeen': layersHintSeen"));
    expect(settings, contains('markLayersHintSeen'));
    expect(main, contains('if (_layersHintVisible)'));
    expect(main, contains('AppSettings.instance.layersHintSeen'));
    expect(main, contains('markLayersHintSeen()'));
  });

  test('layers hint: auto-hides after 5 seconds', () {
    expect(main, contains('Timer(const Duration(seconds: 5)'));
    expect(main, contains('_layersHintVisible = false'));
    expect(main, contains('_layersHintTimer?.cancel()'));
  });
}
