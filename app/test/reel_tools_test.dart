import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:vydra/reel_tools.dart';

Uint8List img(int w, int h, int r, int g, int b) {
  final Uint8List a = Uint8List(w * h * 4);
  for (int i = 0; i < w * h; i++) {
    a[i * 4] = r; a[i * 4 + 1] = g; a[i * 4 + 2] = b; a[i * 4 + 3] = 255;
  }
  return a;
}

void main() {
  test('slit reel defaults exact + outside darker than strip', () {
    expect(SlitParams.reel.exposure, -5.68);
    expect(SlitParams.reel.opacity, 0.55);
    final Uint8List out = slitGoldenLightRgba(img(100, 100, 180, 140, 120), 100, 100);
    final int strip = out[(50 * 100 + 52) * 4];
    final int far = out[(50 * 100 + 2) * 4];
    expect(strip, greaterThan(far + 30));
  });
  test('slit v2 retains more shadow than reel', () {
    final Uint8List a = slitGoldenLightRgba(img(100, 100, 180, 140, 120), 100, 100);
    final Uint8List b = slitGoldenLightRgba(
        img(100, 100, 180, 140, 120), 100, 100, SlitParams.v2);
    expect(b[(50 * 100 + 2) * 4], greaterThan(a[(50 * 100 + 2) * 4]));
  });
  test('aura disc red beside head, fill default 55', () {
    expect(AuraParams.reel.discFrac, 0.72);
    expect(AuraParams.reel.fill, 0.55);
    final Uint8List out = auraSunsetRgba(img(100, 100, 90, 100, 110), 100, 100);
    final int i = (38 * 100 + 85) * 4;
    expect(out[i], greaterThan(out[i + 1] + 40));
  });
  test('karaoke appends words, glow grows', () {
    expect(karaokeFrame('Hello My Love', 0).text, 'hello');
    expect(karaokeFrame('Hello My Love', 2).text, 'hello my love');
    expect(karaokeFrame('a b c', 2).glowOpacity,
        greaterThan(karaokeFrame('a b c', 0).glowOpacity));
    expect(kKaraokeGlowArgb, 0xFFC6F542);
  });
  test('passport violet exact, corners fill, tilt moves head', () {
    expect(kPassportVioletArgb, 0xFF5F44D6);
    final Uint8List flat = passportStraightenRgba(
        img(100, 100, 200, 180, 160), 100, 100,
        const PassportParams(tiltDeg: 0));
    expect(flat[0], 0x5F); expect(flat[1], 0x44); expect(flat[2], 0xD6);
    final int c = (50 * 100 + 50) * 4;
    expect(flat[c], 200);
    final Uint8List src = img(100, 100, 10, 10, 10);
    for (int y = 0; y < 60; y++) {
      final int i = (y * 100 + 50) * 4;
      src[i] = 255; src[i + 1] = 255; src[i + 2] = 255;
    }
    final Uint8List tilted = passportStraightenRgba(src, 100, 100,
        const PassportParams(tiltDeg: 15));
    final int top = (10 * 100 + 50) * 4;
    expect(tilted[top], lessThan(200)); // head stripe rotated away
    // v2 jaw100 collar0 falloff + plate/shadow defaults
    expect(PassportParams.reel.jawY, lessThan(PassportParams.reel.collarY));
    expect(PassportParams.reel.chinShadow, 0.16);
    expect(PassportParams.reel.plateExpand, greaterThan(0));
  });
  test('dual lighting reel exact red left blue right bw bright', () {
    expect(kDualRedArgb, 0xFFFF0000);
    expect(kDualBlueArgb, 0xFF0903FC);
    expect(DualLightingParams.reel.opacity, 1.0);
    expect(DualLightingParams.reel.scale, 100);
    final Uint8List out = dualLightingRgba(img(101, 10, 30, 30, 30), 101, 10);
    expect(out[0], 255); expect(out[1], 0); expect(out[2], 0);
    final int r = (5 * 101 + 100) * 4;
    expect(out[r], 9); expect(out[r + 1], 3); expect(out[r + 2], 252);
    final Uint8List bright =
        dualLightingRgba(img(101, 10, 230, 230, 230), 101, 10);
    expect(bright[0], 230); expect(bright[r], 230);
  });
  test('faded brighten reel exact curve + sat33', () {
    expect(FadedParams.reel.hue, 0);
    expect(FadedParams.reel.saturation, 33);
    expect(FadedParams.reel.lightness, 0);
    final List<double> lut = fadedCurveLut();
    expect(lut[0], 0); expect(lut[255], 255); // endpoints fixed
    expect(lut[64], 98); expect(lut[128], 170); expect(lut[192], 226);
    expect(lut[96], greaterThan(96 + 15)); // steep above diagonal
    final Uint8List out =
        fadedPhotoBrightenRgba(img(4, 4, 140, 100, 90), 4, 4);
    expect(out[0], greaterThan(140)); // brightened
    expect(out[0] - out[2], greaterThan(50)); // saturation grew
    final Uint8List bw = fadedPhotoBrightenRgba(img(2, 1, 0, 0, 0), 2, 1);
    expect(bw[0], 0);
    // v2: highlight shoulder, no hard clip, skin protected
    final List<double> lut2 = fadedCurveLut(kFadedV2CurvePoints);
    expect(lut2[255], 250); expect(lut2[128], 162);
    final Uint8List white =
        fadedPhotoBrightenRgba(img(2, 1, 255, 255, 255), 2, 1);
    expect(white[0], lessThanOrEqualTo(253));
    expect(white[0], greaterThanOrEqualTo(245));
    final Uint8List skinPx =
        fadedPhotoBrightenRgba(img(2, 1, 230, 200, 180), 2, 1);
    expect(skinPx[0], lessThanOrEqualTo(245));
  });
  test('color burn channel', () {
    expect(colorBurnChannel(1, 0.5), 1);
    expect(colorBurnChannel(0.5, 1), 0.5);
  });
}
