// Effects tabs round 2026-12-22: signed Texture/Clarity/
// Dehaze/Vignette, Glow, vignette shape, grain detail.
import 'package:flutter_test/flutter_test.dart';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:vydra/grade_lut.dart';
import 'package:vydra/project.dart';

void main() {
  dehazeTests();
  defringeTests();
  autoNrTests();
  threeToolsTests();
  sharpenCaTests();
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
  test('defringe 0 identity, 100 cuts purple fringe', () {
    // Vertical black/white edge with red fringe left, cyan right.
    const int w = 32, h = 16;
    final Uint8List px = Uint8List(w * h * 4);
    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        final int o = (y * w + x) * 4;
        if (x < 14) { px[o]=20; px[o+1]=20; px[o+2]=20; }
        else if (x == 14) { px[o]=180; px[o+1]=60; px[o+2]=180; }
        else if (x == 15) { px[o]=160; px[o+1]=80; px[o+2]=160; }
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

void threeToolsTests() {
  // 2026-12-25: Texture/Clarity/Grain/Glow web RGBA twins,
  // lens-blur region, WB eyedropper projection + rejection.
  Uint8List checker(int w, int h) {
    final Uint8List px = Uint8List(w * h * 4);
    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        final int o = (y * w + x) * 4;
        final int v = ((x ~/ 4) + (y ~/ 4)) % 2 == 0 ? 90 : 170;
        px[o] = v; px[o + 1] = v; px[o + 2] = v; px[o + 3] = 255;
      }
    }
    return px;
  }

  double spread(Uint8List px) {
    double mean = 0;
    final int n = px.length ~/ 4;
    for (int i = 0; i < n; i++) {
      mean += px[i * 4];
    }
    mean /= n;
    double v = 0;
    for (int i = 0; i < n; i++) {
      final double d = px[i * 4] - mean;
      v += d * d;
    }
    return v / n;
  }

  test('web spatial twins: identity at 0, texture/clarity bite', () {
    final Uint8List px = checker(64, 64);
    expect(applyTextureRgba(px, 64, 64, 0), px);
    expect(applyClarityRgba(px, 64, 64, 0), px);
    expect(applyGrainRgba(px, 64, 64, 0), px);
    expect(applyGlowRgba(px, 64, 64, 0), px);
    expect(spread(applyTextureRgba(px, 64, 64, 100)),
        greaterThan(spread(px)));
    expect(spread(applyTextureRgba(px, 64, 64, -100)),
        lessThan(spread(px)));
    expect(spread(applyClarityRgba(px, 64, 64, 100)),
        greaterThan(spread(px)));
    // Grain adds variance on a flat field, deterministically.
    final Uint8List flat = Uint8List(64 * 64 * 4);
    for (int i = 0; i < 64 * 64; i++) {
      flat[i * 4] = 128; flat[i * 4 + 1] = 128;
      flat[i * 4 + 2] = 128; flat[i * 4 + 3] = 255;
    }
    final Uint8List grained = applyGrainRgba(flat, 64, 64, 80);
    expect(spread(grained), greaterThan(0));
    expect(applyGrainRgba(flat, 64, 64, 80), grained);
    // Glow lifts around a bright block, identity elsewhere-ish.
    final Uint8List bright = Uint8List.fromList(flat);
    for (int y = 28; y < 36; y++) {
      for (int x = 28; x < 36; x++) {
        final int o = (y * 64 + x) * 4;
        bright[o] = 255; bright[o + 1] = 255; bright[o + 2] = 255;
      }
    }
    final Uint8List glowed = applyGlowRgba(bright, 64, 64, 100);
    expect(glowed[(32 * 64 + 44) * 4],
        greaterThan(bright[(32 * 64 + 44) * 4]));
  });

  test('lens region: inside sharp, outside blurred, mode JSON', () {
    final Uint8List px = checker(96, 96);
    final Uint8List out = applyLensBlurRegionRgba(px, 96, 96,
        oval: false, x: 0.25, y: 0.25, rw: 0.5, rh: 0.5,
        feather: 20, strength: 100);
    // Centre pixel unchanged; corner smoothed toward mean.
    expect(out[(48 * 96 + 48) * 4], px[(48 * 96 + 48) * 4]);
    expect((out[0] - 130).abs(), lessThan((px[0] - 130).abs()));
    const MaskBlurRegion lens = MaskBlurRegion(
        shape: 'oval', x: 0.2, y: 0.2, w: 0.6, h: 0.6,
        mode: 'lens');
    final MaskBlurRegion back =
        MaskBlurRegion.fromJson(lens.toJson());
    expect(back.mode, 'lens');
    expect(back.signature, lens.signature);
    expect(lens.toSpatialMap()['mode'], 'lens');
    // Old JSON without mode loads as mask.
    expect(
        MaskBlurRegion.fromJson(<String, dynamic>{
          'shape': 'rect', 'x': 0.1, 'y': 0.1, 'w': 0.5, 'h': 0.5
        }).mode,
        'mask');
  });

  test('wb eyedropper: neutral zero, warm cast cools, rejects', () {
    final neutral = wbEyedropperTempTint(0.5, 0.5, 0.5);
    expect(neutral.reason, isNull);
    expect(neutral.temperature, 0);
    expect(neutral.tint, 0);
    // Warm sample (more R, less B) needs cooling: temperature
    // slider negative.
    final warm = wbEyedropperTempTint(0.62, 0.5, 0.38);
    expect(warm.reason, isNull);
    expect(warm.temperature, lessThan(0));
    expect(wbEyedropperTempTint(1.0, 0.99, 0.97).reason,
        isNotNull);
    expect(wbEyedropperTempTint(0.03, 0.02, 0.02).reason,
        isNotNull);
  });

  test('temp/tint projection is exact (2026-12-25 v2)', () {
    // Gains built from sliders must project back to the same
    // sliders, including strong tint (old approx: up to 30
    // tint points of error).
    for (final double tt in <double>[-1, -0.5, 0, 0.5, 1]) {
      for (final double ti in <double>[-1, -0.5, 0, 0.5, 1]) {
        final double gr = math.exp(0.22 * tt + 0.06 * ti);
        final double gg = math.exp(-0.12 * ti);
        final double gb = math.exp(-0.26 * tt + 0.06 * ti);
        final proj = projectTempTint(gr, gg, gb);
        expect(proj.temperature, closeTo(tt, 1e-9));
        expect(proj.tint, closeTo(ti, 1e-9));
      }
    }
  });

  test('grain is continuous value noise, not hard cells', () {
    final Uint8List flat = Uint8List(128 * 128 * 4);
    for (int i = 0; i < 128 * 128; i++) {
      flat[i * 4] = 128; flat[i * 4 + 1] = 128;
      flat[i * 4 + 2] = 128; flat[i * 4 + 3] = 255;
    }
    final Uint8List g = applyGrainRgba(flat, 128, 128, 80);
    int zeroSteps = 0;
    int steps = 0;
    int maxStep = 0;
    for (int y = 0; y < 128; y++) {
      for (int x = 0; x < 127; x++) {
        final int d =
            (g[(y * 128 + x + 1) * 4] - g[(y * 128 + x) * 4]).abs();
        if (d == 0) zeroSteps++;
        if (d > maxStep) maxStep = d;
        steps++;
      }
    }
    // Old cell noise: ~64% zero steps, cliffs between cells.
    expect(zeroSteps / steps, lessThan(0.35));
    expect(maxStep, lessThan(40));
    expect(spread(g), greaterThan(0));
  });
}

void sharpenCaTests() {
  test('sharpen/CA round-trip + spatial + merge + defaults', () {
    const GradeSettings g = GradeSettings(
        sharpen: 50, sharpenRadius: 18, sharpenDetail: 60,
        sharpenMasking: 40, caRed: -50, caBlue: 33);
    final GradeSettings back = GradeSettings.fromJson(g.toJson());
    expect(back.sharpenRadius, 18);
    expect(back.sharpenDetail, 60);
    expect(back.sharpenMasking, 40);
    expect(back.caRed, -50);
    expect(back.caBlue, 33);
    expect(g.signature, back.signature);
    expect(g.spatialParams(null)!['sharpenRadius'], 1.8);
    expect(g.spatialParams(null)!['caRed'], -0.5);
    expect(const GradeSettings().sharpenRadius, 10);
    expect(const GradeSettings().sharpenDetail, 25);
    // Old JSON without the new keys loads defaults.
    final GradeSettings old = GradeSettings.fromJson(
        <String, dynamic>{'sharpen': 40});
    expect(old.sharpenRadius, 10);
    expect(old.sharpenDetail, 25);
    final GradeSettings m = spatialMergeOf(<GradeLayer>[
      const GradeLayer(settings: GradeSettings(
          sharpen: 50, sharpenRadius: 20, sharpenDetail: 70,
          caRed: -40)),
    ]);
    expect(m.sharpenRadius, 20);
    expect(m.sharpenDetail, 70);
    expect(m.caRed, -40);
  });

  test('sharpen: identity at 0, steepens edge, masking spares flat',
      () {
    const int w = 64, h = 64;
    final Uint8List px = Uint8List(w * h * 4);
    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        final int o = (y * w + x) * 4;
        final int v = x < 32 ? 80 : 176;
        px[o] = v; px[o + 1] = v; px[o + 2] = v; px[o + 3] = 255;
      }
    }
    expect(applySharpenRgba(px, w, h, 0), px);
    final Uint8List out = applySharpenRgba(px, w, h, 50);
    // Edge steepens: just left of edge darker or right brighter.
    final int left = out[(32 * w + 31) * 4];
    final int right = out[(32 * w + 32) * 4];
    expect(right - left, greaterThan(96));
    // Flat far from edge untouched.
    expect(out[(32 * w + 4) * 4], 80);
    expect(out[3], 255);
  });

  test('CA: identity at 0, auto estimate recovers synthetic scale',
      () {
    const int w = 256, h = 256;
    // Checker-ish texture so gradients exist everywhere.
    final Uint8List px = Uint8List(w * h * 4);
    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        final int o = (y * w + x) * 4;
        final int v = ((x ~/ 8) + (y ~/ 8)) % 2 == 0 ? 60 : 200;
        px[o] = v; px[o + 1] = v; px[o + 2] = v; px[o + 3] = 255;
      }
    }
    expect(applyCaRgba(px, w, h, 0, 0), px);
    // Clean picture estimates near zero.
    final clean = estimateCaRgba(px, w, h);
    expect(clean.caRed.abs(), lessThan(20));
    expect(clean.caBlue.abs(), lessThan(20));
    // Fringed by resampling red/blue at -50/+50; auto must
    // find roughly the inverse correction (+50/-50 sliders
    // undo it), i.e. opposite signs.
    final Uint8List fringed = applyCaRgba(px, w, h, -50, 50);
    final est = estimateCaRgba(fringed, w, h);
    expect(est.caRed, greaterThan(10));
    expect(est.caBlue, lessThan(-10));
  });
}
