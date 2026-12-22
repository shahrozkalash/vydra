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
  test('color burn channel', () {
    expect(colorBurnChannel(1, 0.5), 1);
    expect(colorBurnChannel(0.5, 1), 0.5);
  });
}
