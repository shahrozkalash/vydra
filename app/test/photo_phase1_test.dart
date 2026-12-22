// Photo roadmap Phase 1 (2026-12-22): auto tone, film
// profiles, grading wheels, custom presets. Photo-only.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vydra/photo_develop.dart';
import 'package:vydra/project.dart';

Uint8List solid(int r, int g, int b, {int w = 16, int h = 16}) {
  final Uint8List px = Uint8List(w * h * 4);
  for (int i = 0; i < w * h; i++) {
    px[i * 4] = r;
    px[i * 4 + 1] = g;
    px[i * 4 + 2] = b;
    px[i * 4 + 3] = 255;
  }
  return px;
}

void main() {
  test('auto tone lifts a dark dull photo, calms a bright one', () {
    final GradeSettings dark = photoAutoTone(solid(40, 42, 44), 16, 16);
    expect(dark.exposure, greaterThan(0));
    final GradeSettings bright =
        photoAutoTone(solid(235, 233, 230), 16, 16);
    expect(bright.exposure, lessThan(0));
    expect(photoAutoTone(Uint8List(0), 0, 0).isNeutral, isTrue);
  });

  test('auto tone counters a blue cast', () {
    final GradeSettings g = photoAutoTone(solid(80, 100, 160), 16, 16);
    expect(g.temperature, greaterThan(0)); // warm against blue
  });

  test('wheel hue/amount round-trips, zero is exact neutral', () {
    const GradeSettings base = GradeSettings();
    final GradeSettings teal =
        photoGradeWithWheel(base, 0, 190, 60);
    final ({double hue, double amount}) back =
        photoWheelHueAmount(teal, 0);
    expect(back.hue, closeTo(190, 2));
    expect(back.amount, closeTo(60, 2));
    final GradeSettings off = photoGradeWithWheel(teal, 0, 190, 0);
    expect(off.wheelAt(0, 0), 0);
    expect(off.isNeutral, isTrue);
    // Other bands untouched.
    expect(teal.wheelAt(2, 0), 0);
  });

  test('split tone = shadows + highlights bands together', () {
    GradeSettings g = const GradeSettings();
    g = photoGradeWithWheel(g, 0, 210, 50);
    g = photoGradeWithWheel(g, 2, 40, 50);
    expect(photoWheelHueAmount(g, 0).amount, closeTo(50, 2));
    expect(photoWheelHueAmount(g, 2).amount, closeTo(50, 2));
    expect(photoWheelHueAmount(g, 1).amount, 0);
  });

  test('custom presets encode/decode, corrupt entries skipped', () {
    final List<PhotoPreset> presets = <PhotoPreset>[
      const PhotoPreset(
          'Mine', GradeSettings(exposure: 20, dehaze: 14, grain: 10)),
    ];
    final List<PhotoPreset> back =
        decodePhotoPresets(encodePhotoPresets(presets));
    expect(back.length, 1);
    expect(back.first.name, 'Mine');
    expect(back.first.grade.exposure, 20);
    expect(back.first.grade.dehaze, 14);
    expect(decodePhotoPresets('not json'), isEmpty);
    expect(decodePhotoPresets('[{"bad":1}]'), isEmpty);
    expect(decodePhotoPresets(null), isEmpty);
  });

  test('film profiles are real non-neutral grades', () {
    expect(kFilmProfiles.length, 3);
    for (final DevelopProfile p in kFilmProfiles) {
      expect(p.grade.isNeutral, isFalse, reason: p.name);
    }
  });
}
