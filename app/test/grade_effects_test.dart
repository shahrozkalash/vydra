// Effects tabs round 2026-12-22: signed Texture/Clarity/
// Dehaze/Vignette, Glow, vignette shape, grain detail.
import 'package:flutter_test/flutter_test.dart';
import 'dart:typed_data';
import 'package:vydra/grade_lut.dart';
import 'package:vydra/project.dart';

void main() {
  dehazeTests();
  defringeTests();
  autoNrTests();
  test('signed effects round-trip JSON', () {
    const GradeSettings g = GradeSettings(
      texture: -40, clarity: -25, dehaze: 14, glow: 30,
      vignette: -20, vignetteMidpoint: 70, vignetteFeather: 20, defringe: 65,
      vignetteRoundness: -50, grain: 40, grainSize: 80,
      grainRoughness: 10,
    );
    final GradeSettings back = GradeSettings.fromJson(g.toJson());
    expect(back.texture, -40);
    expect(back.clarity, -25);
    expect(back.dehaze, 14);
    expect(back.glow, 30);
    expect(back.defringe, 65);
    expect(g.spatialParams(null)!['defringe'], 0.65);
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

void defringeTests() {
  test('defringe 0 identity, 100 cuts synthetic CA fringe', () {
    // Vertical black/white edge with red fringe left, cyan right.
    const int w = 32, h = 16;
    final Uint8List px = Uint8List(w * h * 4);
    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        final int o = (y * w + x) * 4;
        if (x < 14) { px[o]=20; px[o+1]=20; px[o+2]=20; }
        else if (x == 14) { px[o]=200; px[o+1]=60; px[o+2]=60; }
        else if (x == 15) { px[o]=60; px[o+1]=200; px[o+2]=200; }
        else { px[o]=235; px[o+1]=235; px[o+2]=235; }
        px[o + 3] = 255;
      }
    }
    expect(applyDefringeRgba(px, w, h, 0), px);
    final Uint8List out = applyDefringeRgba(px, w, h, 100);
    double fringe(Uint8List p) {
      double s = 0;
      for (final int x in <int>[14, 15]) {
        final int o = (8 * w + x) * 4;
        final int mx = [p[o], p[o+1], p[o+2]].reduce((a,b)=>a>b?a:b);
        final int mn = [p[o], p[o+1], p[o+2]].reduce((a,b)=>a<b?a:b);
        s += mx - mn;
      }
      return s;
    }
    expect(fringe(out), lessThan(fringe(px) * 0.7));
    // Flat area untouched.
    expect(out[(8 * w + 4) * 4], 20);
  });
}

void autoNrTests() {
  test('auto NR round-trip + spatial + merge', () {
    const GradeSettings g = GradeSettings(nrAuto: 80);
    final GradeSettings back = GradeSettings.fromJson(g.toJson());
    expect(back.nrAuto, 80);
    expect(g.spatialParams(null)!['nrAuto'], 0.8);
    expect(g.isNeutral, isFalse);
    expect(g.hasSpatial, isTrue);
    expect(g.signature, back.signature);
    final GradeSettings m = spatialMergeOf(<GradeLayer>[
      const GradeLayer(settings: GradeSettings(nrAuto: 60)),
    ]);
    expect(m.nrAuto, 60);
    expect(const GradeSettings().nrAuto, 0);
  });

  test('auto NR: clean exact, noisy smoothed, anchors sane', () {
    const int w = 64, h = 64;
    final Uint8List clean = Uint8List(w * h * 4);
    for (int i = 0; i < w * h; i++) {
      clean[i * 4] = 120; clean[i * 4 + 1] = 130;
      clean[i * 4 + 2] = 140; clean[i * 4 + 3] = 255;
    }
    expect(estimateNoiseSigmaLevelsRgba(clean, w, h), 0);
    expect(applyAutoNrRgba(clean, w, h, 100), clean);
    expect(autoNrParams(0.5).$1, 0);
    expect(autoNrParams(6.8).$1, closeTo(0.85, 1e-9));
    expect(autoNrParams(19).$3, closeTo(0.5, 1e-9));
    // Deterministic pseudo-noise around a flat field.
    final Uint8List noisy = Uint8List.fromList(clean);
    int seed = 7;
    for (int i = 0; i < w * h; i++) {
      seed = (seed * 1103515245 + 12345) & 0x7fffffff;
      final int d = (seed % 61) - 30;
      for (int c = 0; c < 3; c++) {
        noisy[i * 4 + c] = (clean[i * 4 + c] + d).clamp(0, 255);
      }
    }
    double mae(Uint8List p) {
      double s = 0;
      for (int i = 0; i < w * h * 4; i++) {
        s += (p[i] - clean[i]).abs();
      }
      return s / (w * h * 4);
    }
    expect(estimateNoiseSigmaLevelsRgba(noisy, w, h), greaterThan(5));
    expect(mae(applyAutoNrRgba(noisy, w, h, 100)),
        lessThan(mae(noisy) * 0.6));
  });
}
