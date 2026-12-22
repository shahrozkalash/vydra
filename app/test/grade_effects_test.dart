// Effects tabs round 2026-12-22: signed Texture/Clarity/
// Dehaze/Vignette, Glow, vignette shape, grain detail.
import 'package:flutter_test/flutter_test.dart';
import 'package:vydra/project.dart';

void main() {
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
