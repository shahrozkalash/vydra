// Effects tabs round 2026-12-22: signed Texture/Clarity/
// Dehaze/Vignette, Glow, vignette shape, grain detail.
import 'package:flutter_test/flutter_test.dart';
import 'dart:typed_data';
import 'package:vydra/grade_lut.dart';
import 'package:vydra/project.dart';

void main() {
  dehazeTests();
  test('signed effects round-trip JSON', () {
    const GradeSettings g = GradeSettings(
      texture: -40, clarity: -25, dehaze: 14, glow: 30,
      vignette: -20, vignetteMidpoint: 70, vignetteFeather: 20,
      vignetteRoundness: -50, grain: 40, grainSize: 80,
      grainRoughness: 10,
    );
    final GradeSettings back = GradeSettings.fromJson(g.toJson());
    expect(back.texture, -40);
    expect(back.clarity, -25);
    expect(back.dehaze, 14);
    expect(back.glow, 30);
    expect(back.vignette, -20);
    expect(back.vignetteMidpoint, 70);
    expect(back.grainSize, 80);
    expect(g.isNeutral, isFalse);
    expect(g.hasSpatial, isTrue);
    expect(g.spatialParams(null)!['dehaze'], 0.14);
    expect(g.signature, back.signature);
  });

  test('old positive-only JSON still loads', () {
    final GradeSettings g = GradeSettings.fromJson(
        <String, dynamic>{'clarity': 50, 'vignette': 30});
    expect(g.clarity, 50);
    expect(g.texture, 0);
    expect(g.vignetteMidpoint, 50);
  });

  test('spatial merge: last layer wins, detail follows amount', () {
    final GradeSettings m = spatialMergeOf(<GradeLayer>[
      const GradeLayer(
          settings: GradeSettings(dehaze: 20, grain: 10, grainSize: 90)),
      const GradeLayer(
          settings: GradeSettings(texture: -30, grain: 50, grainSize: 20)),
    ]);
    expect(m.dehaze, 20);
    expect(m.texture, -30);
    expect(m.grain, 50);
    expect(m.grainSize, 20);
  });
}

void dehazeTests() {
  // Synthetic haze: clean colours veiled toward airlight 0.9
  // at t=0.45. Dehaze +100 must move pixels back toward clean
  // (darker, more saturated); -100 must add veil; 0 identity.
  Uint8List hazy() {
    const List<List<int>> clean = <List<int>>[
      <int>[30, 90, 160], <int>[180, 60, 40],
      <int>[40, 140, 60], <int>[200, 180, 90],
    ];
    final Uint8List px = Uint8List(64 * 64 * 4);
    for (int i = 0; i < 64 * 64; i++) {
      final List<int> c = clean[(i ~/ 64) % 4];
      for (int ch = 0; ch < 3; ch++) {
        px[i * 4 + ch] = (c[ch] * 0.45 + 230 * 0.55).round();
      }
      px[i * 4 + 3] = 255;
    }
    return px;
  }

  double mean(Uint8List px) {
    int s = 0;
    for (int i = 0; i < px.length; i += 4) {
      s += px[i] + px[i + 1] + px[i + 2];
    }
    return s / (px.length / 4 * 3);
  }

  test('web dehaze +100 clears synthetic haze', () {
    final Uint8List src = hazy();
    final Uint8List out = applyDehazeRgba(src, 64, 64, 100);
    expect(mean(out), lessThan(mean(src) - 15));
    expect(out[3], 255);
  });
  test('web dehaze -100 adds veil, 0 identity', () {
    final Uint8List src = hazy();
    expect(mean(applyDehazeRgba(src, 64, 64, -100)),
        greaterThan(mean(src) + 5));
    expect(applyDehazeRgba(src, 64, 64, 0), src);
  });
}
