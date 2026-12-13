import 'dart:math' as math;

/// Passport mode maths — the parts worth keeping from a
/// remove.bg-based reference implementation (reviewed
/// 2026-12-11), rebuilt on Vydra's own pipeline: cutout
/// mask (cutout_tools / Finder) instead of a paid API,
/// restore_tools stages instead of fake "sharpness =
/// contrast", real 35x45 crop, print-sheet export.
///
/// Pure logic, no Flutter imports: crop geometry, background
/// swatches, filter presets as grade parameters, restore
/// strength from measured sharpness, 4x6 print-sheet layout.
/// Python twin: tools/passport_tools.py (verified on the two
/// 2026-12-11 portraits; face sharpness 233 / 285 vs 374 /
/// 189 for a generative enhancer).

/// Passport photo standard: 35 x 45 mm.
const double passportAspect = 35.0 / 45.0;
const int passportWidthPx = 1050; // 35 mm at 300 dpi
const int passportHeightPx = 1350; // 45 mm at 300 dpi

/// Background swatches (ARGB). Passport blue is the measured
/// studio blue used in the verified pipeline, not pure
/// #0000FF, which prints harsh and clips in CMYK.
const Map<String, int> passportBackgrounds = <String, int>{
  'Passport Blue': 0xFF2F6FB2,
  'White': 0xFFFFFFFF,
  'Light Grey': 0xFFD9D9D9,
  'Red': 0xFFC0272D,
  'Sky': 0xFF87B5D6,
};

/// Stage-2 edge refinement parameters (reviewed 2026-12-12):
/// alpha remap -> erode -> feather -> guided refine ->
/// decontaminate. Radii scale with the short side — a fixed
/// 1px erode / 2px feather is right near 650px wide and
/// invisible at 4000px. The native twin lives in
/// NativeMedia.refineCutoutMask (Kotlin); the Python twin is
/// passport_tools.refine_alpha. Feather alone spreads bright
/// edge RGB into a halo, so it never ships without the erode
/// before it and decontamination after it.
class EdgeRefineParams {
  const EdgeRefineParams(this.erodePx, this.featherSigma);
  final int erodePx;
  final double featherSigma;
}

EdgeRefineParams edgeRefineParamsFor(int width, int height) {
  final int shortSide = width < height ? width : height;
  if (shortSide < 1440) return const EdgeRefineParams(1, 0.9);
  return const EdgeRefineParams(2, 1.6);
}

/// Studio cloth blue gradient stops (ARGB, top -> bottom),
/// sampled from the 2026-12-12 reference portrait. Profile /
/// print look only — official ID photos keep the flat
/// 'Passport Blue' above (uniform-background rules). The
/// canvas background is still a flat ARGB, so this gradient
/// is consumed by the native/Python composite, not offered
/// as a canvas swatch yet (no fake tiles).
const List<int> studioBlueGradientStops = <int>[
  0xFF1E487A, // (30, 72, 122)
  0xFF2E629E, // (46, 98, 158)
  0xFF3F76B0, // (63, 118, 176)
];

/// Passport geometry from the mask width profile (Meta
/// anthropometry idea, corrected 2026-12-12 — see
/// passport_tools.analyze_mask_geometry for the three fixes:
/// pakol width-excess hat detection, eye-at-57% is from the
/// bottom not the top, chin is not the neck minimum).
/// Native twin: PassportGeometry.kt in the plugin; it returns
/// these normalized floats, Dart only does the crop below.
class PassportGeometry {
  const PassportGeometry({
    required this.hatTop,
    required this.skullTop,
    required this.chinY,
    required this.eyeY,
    required this.centerX,
    required this.frameHeadHeight,
    required this.confidence,
    required this.flags,
  });
  final double hatTop; // 0..1 of image height, incl. pakol
  final double skullTop;
  final double chinY;
  final double eyeY;
  final double centerX; // 0..1 of image width
  final double frameHeadHeight; // chin-hatTop when hat, else chin-skull
  final double confidence;
  final List<String> flags;
}

/// 35:45 crop from mask geometry: framing head at 74% of frame
/// height, 8% margin above it, centred on the head. Zooms out
/// at edges — never stretches, never cuts the pakol.
PassportCrop passportCropForGeometry({
  required double imageWidth,
  required double imageHeight,
  required PassportGeometry geo,
  double headTarget = 0.74,
}) {
  double frameH = geo.frameHeadHeight * imageHeight / headTarget;
  double frameW = frameH * passportAspect;
  if (frameW > imageWidth) {
    frameW = imageWidth;
    frameH = frameW / passportAspect;
  }
  if (frameH > imageHeight) {
    frameH = imageHeight;
    frameW = frameH * passportAspect;
  }
  double x = geo.centerX * imageWidth - frameW / 2;
  double y = geo.hatTop * imageHeight - frameH * 0.08;
  x = x.clamp(0.0, math.max(0.0, imageWidth - frameW));
  y = y.clamp(0.0, math.max(0.0, imageHeight - frameH));
  return PassportCrop(x, y, frameW, frameH);
}

/// A crop rectangle in source pixels.
class PassportCrop {
  const PassportCrop(this.x, this.y, this.width, this.height);
  final double x;
  final double y;
  final double width;
  final double height;
}

/// 35:45 crop around a subject bounding box (source pixels).
///
/// Rules from the verified pipeline: the subject (head +
/// shoulders) fills the width with a small margin, headroom
/// above the subject top is ~6% of crop height, and the crop
/// is clamped inside the frame. If the subject box is wider
/// than tall (landscape group), height drives the crop.
PassportCrop passportCropForSubject({
  required double imageWidth,
  required double imageHeight,
  required double subjectX,
  required double subjectY,
  required double subjectWidth,
  required double subjectHeight,
}) {
  // Width needed so subject occupies ~88% of crop width.
  double cropW = subjectWidth / 0.88;
  double cropH = cropW / passportAspect;
  // Height needed so subject top sits ~6% below crop top and
  // the subject bottom is inside the crop.
  final double needH = subjectHeight / 0.94;
  if (needH > cropH) {
    cropH = needH;
    cropW = cropH * passportAspect;
  }
  // Clamp to frame, preserving aspect.
  if (cropW > imageWidth) {
    cropW = imageWidth;
    cropH = cropW / passportAspect;
  }
  if (cropH > imageHeight) {
    cropH = imageHeight;
    cropW = cropH * passportAspect;
  }
  final double cx = subjectX + subjectWidth / 2;
  double x = cx - cropW / 2;
  double y = subjectY - cropH * 0.06;
  x = x.clamp(0.0, math.max(0.0, imageWidth - cropW));
  y = y.clamp(0.0, math.max(0.0, imageHeight - cropH));
  return PassportCrop(x, y, cropW, cropH);
}

/// Filter preset = grade parameters, applied through Vydra's
/// color tools (not stacked on top of a hidden 1.2 default
/// saturation — 'Original' is truly neutral).
class PassportFilter {
  const PassportFilter(this.name, this.brightness, this.contrast,
      this.saturation, this.warmth);
  final String name;
  final double brightness; // multiplier, 1 = neutral
  final double contrast; // multiplier, 1 = neutral
  final double saturation; // multiplier, 1 = neutral
  final double warmth; // -1..1
}

const List<PassportFilter> passportFilters = <PassportFilter>[
  PassportFilter('Original', 1.0, 1.0, 1.0, 0.0),
  PassportFilter('Passport Pro', 1.08, 1.14, 1.10, 0.05),
  PassportFilter('Studio', 1.06, 1.16, 1.14, 0.0),
  PassportFilter('Cinematic', 0.97, 1.24, 1.02, 0.12),
  PassportFilter('Vintage', 1.03, 0.92, 0.72, 0.25),
  PassportFilter('Cool Blue', 1.0, 1.08, 1.04, -0.30),
  PassportFilter('Warm', 1.02, 1.05, 1.08, 0.35),
  PassportFilter('Black & White', 1.02, 1.12, 0.0, 0.0),
];

/// Manual slider state. Defaults are neutral (the reference
/// code defaulted saturation to 1.2, so its "Original" was
/// never original).
class PassportAdjust {
  const PassportAdjust({
    this.brightness = 1.0,
    this.contrast = 1.0,
    this.saturation = 1.0,
    this.exposureStops = 0.0,
    this.warmth = 0.0,
    this.sharpness = 0.0,
  });
  final double brightness; // 0.5..1.5
  final double contrast; // 0.5..1.8
  final double saturation; // 0..2
  final double exposureStops; // -1..1 stops, real exposure
  final double warmth; // -1..1
  final double sharpness; // 0..1, drives restore stages
}

/// Restore-stage strength from measured face sharpness
/// (Laplacian variance at final 1050x1350 size). Blurry
/// faces get full deconvolution + CLAHE; already-sharp
/// faces get a light touch so skin does not go crunchy.
/// Calibrated on the 2026-12-11 portraits: start 9.6 ->
/// strong (final 233), start 24.1 -> mild (final 285).
class RestoreStrength {
  const RestoreStrength(
      this.rlIters, this.rlSigma, this.claheClip, this.clarity, this.sharpen);
  final int rlIters;
  final double rlSigma;
  final double claheClip;
  final double clarity;
  final double sharpen;
}

RestoreStrength restoreStrengthFor(double faceSharpness) {
  if (faceSharpness < 15) {
    return const RestoreStrength(12, 1.1, 1.8, 0.45, 0.60);
  }
  if (faceSharpness < 60) {
    return const RestoreStrength(8, 1.0, 1.4, 0.35, 0.50);
  }
  return const RestoreStrength(4, 0.9, 1.2, 0.25, 0.35);
}

/// 4x6 inch print sheet at 300 dpi: 8 passport photos
/// (35x45 mm each) in a 4x2 grid with cutting gaps.
/// Returns top-left positions (px) for each copy.
List<List<int>> passportPrintSheetPositions() {
  const int thumbW = 413; // 35 mm at 300 dpi
  const int thumbH = 531; // 45 mm at 300 dpi
  const int margin = 54;
  const int gapX = 24;
  const int gapY = 24;
  final List<List<int>> out = <List<int>>[];
  for (int r = 0; r < 2; r++) {
    for (int c = 0; c < 4; c++) {
      out.add(<int>[
        margin + c * (thumbW + gapX),
        margin + r * (thumbH + gapY),
      ]);
    }
  }
  return out;
}
