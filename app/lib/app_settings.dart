import 'dart:convert';
import 'io_shim.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'path_shim.dart';

/// App-level user settings (Premium Feel round, 2026-12-05):
/// today just the touch-feedback toggle, persisted as JSON in
/// the app documents directory next to the project store.
/// Deliberately separate from the license store — settings are
/// preferences, not entitlements, and must never gate anything.
class AppSettings extends ChangeNotifier {
  AppSettings._();

  static final AppSettings instance = AppSettings._();

  bool _loaded = false;
  bool get loaded => _loaded;

  /// Touch feedback (haptics) on key actions. On by default.
  bool hapticsOn = true;

  /// Layers panel hint (Sheroz, 2026-12-27): shown once for
  /// 5 seconds the first time Layers opens, then never again.
  bool layersHintSeen = false;

  /// Double Exposure description (Sheroz, 2026-12-27):
  /// shown once for 5 seconds the first time the panel
  /// opens, then never again.
  bool doubleExposureHintSeen = false;

  Future<File> _file() async {
    final Directory dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/vydra_settings.json');
  }

  /// Loads the settings file if it exists. Never throws — a
  /// missing or corrupt file just means defaults.
  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final File f = await _file();
      if (await f.exists()) {
        final Object? decoded = jsonDecode(await f.readAsString());
        if (decoded is Map<String, dynamic>) {
          hapticsOn = decoded['hapticsOn'] as bool? ?? true;
          layersHintSeen = decoded['layersHintSeen'] as bool? ?? false;
          doubleExposureHintSeen =
              decoded['doubleExposureHintSeen'] as bool? ?? false;
        }
      }
    } catch (_) {
      // Defaults stand.
    }
    notifyListeners();
  }

  Future<void> _save() async {
    try {
      final File f = await _file();
      await f.writeAsString(
        jsonEncode(<String, dynamic>{
          'hapticsOn': hapticsOn,
          'layersHintSeen': layersHintSeen,
          'doubleExposureHintSeen': doubleExposureHintSeen,
        }),
      );
    } catch (_) {
      // A failed save loses the preference, nothing more.
    }
  }

  Future<void> setHapticsOn(bool value) async {
    hapticsOn = value;
    notifyListeners();
    await _save();
  }

  /// Marks the one-time Layers hint as seen, forever.
  Future<void> markLayersHintSeen() async {
    if (layersHintSeen) return;
    layersHintSeen = true;
    await _save();
  }

  /// Marks the one-time Double Exposure description seen.
  Future<void> markDoubleExposureHintSeen() async {
    if (doubleExposureHintSeen) return;
    doubleExposureHintSeen = true;
    await _save();
  }
}

/// The one route for deliberate haptic feedback, so the
/// Profile toggle genuinely controls it. Key actions only —
/// tile taps, split, plan apply, export start — never a buzz
/// on every rebuild or scroll.
class VydraHaptics {
  /// A light tick for a tile or chip tap.
  static void tap() {
    if (AppSettings.instance.hapticsOn) {
      HapticFeedback.lightImpact();
    }
  }

  /// A firmer tick for a committed action (split, apply,
  /// export start).
  static void action() {
    if (AppSettings.instance.hapticsOn) {
      HapticFeedback.mediumImpact();
    }
  }
}
