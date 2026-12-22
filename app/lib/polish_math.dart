/// Frequency-separation polish maths (Sheroz 2026-12-11:
/// "upgrade it for everything", v7 gentle retune after his
/// eyes rejected the rough v5 values).
///
/// Dart twin of tools/color_grade.py `_apply_polish` and
/// tools/clarity_tools.py `_polish_rgb_float`: tone (low
/// frequency) evened toward a wider blur + shadow gamma,
/// detail (high frequency) through a tanh soft-limiter with
/// a noise gate (|high| 0.012 -> 0.042 ramp, 35% raw detail
/// retained in the noise zone). Gate-only instead of
/// per-frame NLM denoise: NLM is expensive and flickers on
/// video; the gate is fixed-parameter and temporally stable.
///
/// This is a SPATIAL stage: it cannot bake into the grade
/// LUT. GradeSettings.polish (0..100) rides spatialParams to
/// the native grade pass; the Kotlin/GL implementation of
/// these parameters is queued native work.
class PolishParams {
  const PolishParams({
    required this.sigmaLow,
    required this.sigmaWide,
    required this.toneEven,
    required this.shadowGamma,
    required this.detailBoost,
    required this.detailCap,
    required this.gateLo,
    required this.gateHi,
    required this.noiseZoneRetain,
    required this.saturation,
  });

  /// Gaussian sigmas in pixels, scaled by frame height
  /// (proof height 1350: sigma 8 / 40).
  final double sigmaLow;
  final double sigmaWide;

  /// 0..0.50 at full polish.
  final double toneEven;

  /// 1.0 -> 0.94 at full polish.
  final double shadowGamma;

  /// 1.0 -> 1.5 at full polish (tanh input multiplier).
  final double detailBoost;

  /// Tanh output cap, 0.38.
  final double detailCap;

  /// Noise gate on |high|: suppress below [gateLo], full
  /// detail at [gateHi].
  final double gateLo;
  final double gateHi;

  /// Raw-detail fraction kept inside the noise zone (0.35).
  final double noiseZoneRetain;

  /// 1.0 -> 1.05 at full polish.
  final double saturation;
}

/// Parameters for [polish] 0..1 on a frame [frameHeight] px
/// tall. polish=0 is identity (stage skipped entirely).
PolishParams polishParams(double polish, int frameHeight) {
  final double p = polish.clamp(0.0, 1.0).toDouble();
  final double scale = (frameHeight < 1 ? 1 : frameHeight) / 1350.0;
  double atLeast(double v, double lo) => v < lo ? lo : v;
  return PolishParams(
    sigmaLow: atLeast(8.0 * scale, 0.5),
    sigmaWide: atLeast(40.0 * scale, 1.0),
    toneEven: 0.50 * p,
    shadowGamma: 1.0 - 0.06 * p,
    detailBoost: 1.0 + 0.5 * p,
    detailCap: 0.38,
    gateLo: 0.012,
    gateHi: 0.042,
    noiseZoneRetain: 0.35,
    saturation: 1.0 + 0.05 * p,
  );
}
