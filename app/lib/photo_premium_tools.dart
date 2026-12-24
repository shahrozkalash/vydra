import 'dart:math' as math;
import 'dart:typed_data';

import 'project.dart';

/// Own photo-only tools from Lightroom Premium audit 2026-12-22.
/// Honest scope: batch style plan, guided geometry from user lines,
/// local content tags (colour/scene statistics, NOT AI object
/// recognition), RAW detection. People View / community / cloud
/// share need face-identity + server accounts — not faked here.

const Set<String> kRawExtensions = <String>{
  'dng', 'cr2', 'cr3', 'nef', 'arw', 'raf', 'orf', 'rw2', 'pef', 'srw',
};

String photoExtension(String path) {
  final String name = path.split('/').last.split('\\').last;
  final int dot = name.lastIndexOf('.');
  return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
}

bool isRawPhotoPath(String path) =>
    kRawExtensions.contains(photoExtension(path));

bool isSupportedPhotoPath(String path) =>
    <String>{'jpg', 'jpeg', 'png', 'webp'}.contains(photoExtension(path));

/// Scale every signed grade field toward neutral. Amount fields
/// with non-zero defaults (midpoints etc.) move toward default.
GradeSettings scalePhotoGrade(GradeSettings g, double strength) {
  final double s = strength.clamp(0.0, 1.0).toDouble();
  int v(int x) => (x * s).round().clamp(-100, 100).toInt();
  int toward(int x, int dflt) =>
      (dflt + (x - dflt) * s).round().clamp(0, 100).toInt();
  return GradeSettings(
    exposure: v(g.exposure), contrast: v(g.contrast),
    highlights: v(g.highlights), shadows: v(g.shadows),
    whites: v(g.whites), blacks: v(g.blacks),
    brilliance: v(g.brilliance), fade: v(g.fade),
    saturation: v(g.saturation), vibrance: v(g.vibrance),
    temperature: v(g.temperature), tint: v(g.tint),
    vignette: v(g.vignette), grain: v(g.grain),
    clarity: v(g.clarity), texture: v(g.texture),
    dehaze: v(g.dehaze), glow: v(g.glow), defringe: v(g.defringe),
    nrAuto: v(g.nrAuto),
    vignetteMidpoint: toward(g.vignetteMidpoint, 50),
    vignetteFeather: toward(g.vignetteFeather, 50),
    vignetteRoundness: v(g.vignetteRoundness),
    grainSize: toward(g.grainSize, 25),
    grainRoughness: toward(g.grainRoughness, 50),
    polish: v(g.polish), noiseReduction: v(g.noiseReduction),
    nrLuminance: v(g.nrLuminance), nrColor: v(g.nrColor),
    nrDetail: toward(g.nrDetail, 50), sharpen: v(g.sharpen),
    sharpenRadius: toward(g.sharpenRadius, 10),
    sharpenDetail: toward(g.sharpenDetail, 25),
    sharpenMasking: v(g.sharpenMasking),
    caRed: v(g.caRed), caBlue: v(g.caBlue),
    perspectiveH: v(g.perspectiveH), perspectiveV: v(g.perspectiveV),
    hsl: <int>[for (final int x in g.hsl) v(x)],
    curves: <int>[for (final int x in g.curves) v(x)],
    wheels: <double>[for (final double x in g.wheels) x * s],
    qualifier: g.qualifier,
  );
}

class BatchStyleItem {
  const BatchStyleItem({
    required this.sourcePath,
    required this.outputName,
    required this.grade,
    required this.skippedReason,
  });
  final String sourcePath;
  final String outputName;
  final GradeSettings grade;
  final String? skippedReason;
  bool get skipped => skippedReason != null;
}

/// Same style to many photos. RAW/unsupported are skipped with a
/// plain reason, never silently rendered wrong.
List<BatchStyleItem> planBatchStyle(
  List<String> paths,
  GradeSettings style, {
  double strength = 1.0,
  String suffix = '_vydra',
}) {
  final GradeSettings grade = scalePhotoGrade(style, strength);
  final Set<String> used = <String>{};
  return <BatchStyleItem>[
    for (final String path in paths)
      () {
        final String file = path.split('/').last.split('\\').last;
        final int dot = file.lastIndexOf('.');
        final String stem = dot < 0 ? file : file.substring(0, dot);
        String out = '$stem$suffix.jpg';
        int n = 2;
        while (used.contains(out)) {
          out = '${stem}${suffix}_$n.jpg';
          n++;
        }
        used.add(out);
        final String? skip = isRawPhotoPath(path)
            ? 'RAW not supported yet'
            : (!isSupportedPhotoPath(path)
                ? 'Unsupported photo format'
                : null);
        return BatchStyleItem(
          sourcePath: path,
          outputName: out,
          grade: grade,
          skippedReason: skip,
        );
      }(),
  ];
}

/// One user-drawn guide line in frame fractions (0..1).
class GuideLine {
  const GuideLine(this.x1, this.y1, this.x2, this.y2);
  final double x1, y1, x2, y2;
  bool get isVertical => (y2 - y1).abs() >= (x2 - x1).abs();
  double get slopeDxDy =>
      (y2 - y1).abs() < 1e-6 ? 0 : (x2 - x1) / (y2 - y1);
  double get slopeDyDx =>
      (x2 - x1).abs() < 1e-6 ? 0 : (y2 - y1) / (x2 - x1);
}

/// Guided Upright convergence: vertical guides converging at
/// the top (building shot looking up) need perspectiveV; the
/// native pass is a symmetric trapezoid, so parallel lean is
/// handled by [guidedStraightenDeg] rotation instead — honest
/// split, sliders stay editable afterwards.
GradeSettings guidedUprightGrade(List<GuideLine> guides) {
  final List<GuideLine> v = <GuideLine>[
    for (final GuideLine g in guides)
      if (g.isVertical) g,
  ]..sort((GuideLine a, GuideLine b) =>
      ((a.x1 + a.x2) / 2).compareTo((b.x1 + b.x2) / 2));
  final List<GuideLine> h = <GuideLine>[
    for (final GuideLine g in guides)
      if (!g.isVertical) g,
  ]..sort((GuideLine a, GuideLine b) =>
      ((a.y1 + a.y2) / 2).compareTo((b.y1 + b.y2) / 2));
  int slider(double convergence) =>
      (convergence * 220).round().clamp(-100, 100).toInt();
  final double vConv = v.length < 2
      ? 0
      : (v.last.slopeDxDy - v.first.slopeDxDy) / 2;
  final double hConv = h.length < 2
      ? 0
      : (h.last.slopeDyDx - h.first.slopeDyDx) / 2;
  return GradeSettings(
    perspectiveV: slider(vConv),
    perspectiveH: slider(hConv),
  );
}

/// Parallel lean / tilted horizon correction angle in degrees
/// for the photo document straighten control (-15..15).
double guidedStraightenDeg(List<GuideLine> guides) {
  final List<double> angles = <double>[
    for (final GuideLine g in guides)
      if (g.isVertical)
        -math.atan(g.slopeDxDy) * 180 / math.pi
      else
        -math.atan(g.slopeDyDx) * 180 / math.pi,
  ];
  if (angles.isEmpty) return 0;
  angles.sort();
  return angles[angles.length ~/ 2].clamp(-15.0, 15.0).toDouble();
}

/// Local content tags from pixels. Colour/scene statistics only:
/// sky-blue top, greenery, warm/cool, dark/bright, monochrome,
/// skin-tone presence. This is search help, not AI recognition —
/// it cannot name objects or people.
List<String> photoContentTags(Uint8List rgba, int width, int height) {
  final int total = width * height;
  if (total == 0 || rgba.length < 4) return const <String>[];
  final int stride = math.max(1, total ~/ 40000);
  int n = 0, topN = 0;
  double luma = 0, sat = 0, warm = 0;
  int sky = 0, green = 0, skin = 0, mono = 0;
  for (int i = 0; i < total; i += stride) {
    final int o = i * 4;
    if (o + 2 >= rgba.length) break;
    final int r = rgba[o], g = rgba[o + 1], b = rgba[o + 2];
    final int y = i ~/ width;
    final double l = (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255;
    final int mx = math.max(r, math.max(g, b));
    final int mn = math.min(r, math.min(g, b));
    luma += l;
    sat += mx == 0 ? 0 : (mx - mn) / mx;
    warm += (r - b) / 255;
    if (mx - mn < 14) mono++;
    if (g > r + 18 && g > b + 10 && g > 70) green++;
    if (r > 95 && g > 40 && b > 20 && r > g && r > b &&
        (r - g) > 12 && (r - g) < 90) {
      skin++;
    }
    if (y < height ~/ 3) {
      topN++;
      if (b > r + 18 && b >= g && b > 90) sky++;
    }
    n++;
  }
  if (n == 0) return const <String>[];
  final List<String> tags = <String>[];
  if (topN > 0 && sky / topN > 0.28) tags.add('sky');
  if (green / n > 0.22) tags.add('greenery');
  if (skin / n > 0.06) tags.add('skin tones');
  if (luma / n < 0.22) tags.add('dark');
  if (luma / n > 0.68) tags.add('bright');
  if (warm / n > 0.10) tags.add('warm');
  if (warm / n < -0.10) tags.add('cool');
  if (sat / n > 0.42) tags.add('vivid');
  if (mono / n > 0.82) tags.add('black and white');
  return tags;
}

const Map<String, List<String>> _tagSynonyms =
    <String, List<String>>{
  'sky': <String>['sky', 'blue', 'outdoor', 'landscape'],
  'greenery': <String>['green', 'nature', 'trees', 'garden', 'outdoor'],
  'skin tones': <String>['portrait', 'people', 'person', 'face'],
  'dark': <String>['dark', 'night', 'low light'],
  'bright': <String>['bright', 'day', 'sunny'],
  'warm': <String>['warm', 'sunset', 'golden'],
  'cool': <String>['cool', 'blue', 'cold'],
  'vivid': <String>['vivid', 'colourful', 'colorful'],
  'black and white': <String>['mono', 'black', 'white', 'bw'],
};

bool photoTagsMatchQuery(List<String> tags, String query) {
  final String q = query.trim().toLowerCase();
  if (q.isEmpty) return true;
  for (final String tag in tags) {
    if (tag.contains(q)) return true;
    for (final String syn in _tagSynonyms[tag] ?? const <String>[]) {
      if (syn.contains(q) || q.contains(syn)) return true;
    }
  }
  return false;
}
