import 'dart:async';

import 'package:flutter/services.dart';

/// Colour statistics of one still image, computed natively —
/// the input the app's Auto Grade heuristic turns into a
/// starting grade. All values are in 0..1 space: channel means,
/// luma percentiles from a 256-bin histogram, and mean HSV-style
/// saturation (max−min)/max averaged over the sampled pixels.
class FrameAnalysis {
  const FrameAnalysis({
    required this.meanR,
    required this.meanG,
    required this.meanB,
    required this.medianLuma,
    required this.p5Luma,
    required this.p95Luma,
    required this.meanSaturation,
  });

  final double meanR;
  final double meanG;
  final double meanB;
  final double medianLuma;
  final double p5Luma;
  final double p95Luma;
  final double meanSaturation;

  static FrameAnalysis? fromMap(Object? value) {
    if (value is! Map) return null;
    double read(String key) {
      final Object? v = value[key];
      return v is num ? v.toDouble() : 0.0;
    }

    return FrameAnalysis(
      meanR: read('meanR'),
      meanG: read('meanG'),
      meanB: read('meanB'),
      medianLuma: read('medianLuma'),
      p5Luma: read('p5Luma'),
      p95Luma: read('p95Luma'),
      meanSaturation: read('meanSaturation'),
    );
  }
}

/// The colour-grade still pipeline (M3): the same 3D LUT the
/// export applies through Media3, applied natively to still
/// images on disk so the editor's preview shows exactly the
/// grade the export will produce — a graded frame at the
/// playhead, and graded filmstrip thumbnails in a batch.
///
/// The LUT transport matches ExportConfig: [lutCube] holds
/// [lutSize]³ packed ARGB ints in R-major order
/// (index = (r × size + g) × size + b). Native applies it with
/// trilinear interpolation and writes JPEG copies into the
/// plugin cache; the returned list mirrors the input list, with
/// null where an image could not be graded.
///
/// Android only for now: the iOS build answers with a typed
/// `grade_not_supported` PlatformException (its export refuses
/// a LUT the same way).
class MobileVideoGrade {
  MobileVideoGrade._();

  static const MethodChannel _channel =
      MethodChannel('mobile_video_pro/export');

  /// Grades each image in [imagePaths] through the LUT and
  /// returns the graded copies' paths (null per failed image).
  /// Throws a [PlatformException] for a malformed LUT or when
  /// the platform build has no grade pipeline.
  static Future<List<String?>> applyLutToImages({
    required List<String> imagePaths,
    required List<int> lutCube,
    required int lutSize,
  }) async {
    final Object? raw = await _channel.invokeMethod<Object?>(
      'applyLutToImages',
      <String, Object?>{
        'imagePaths': imagePaths,
        'lutCube': lutCube,
        'lutSize': lutSize,
      },
    );
    if (raw is List) {
      return raw
          .map((Object? e) => e is String ? e : null)
          .toList(growable: false);
    }
    return List<String?>.filled(imagePaths.length, null);
  }

  /// Computes the colour statistics of the image at [imagePath]
  /// natively (stride-sampled, so full-resolution photos are
  /// cheap). Returns null when the platform answers with
  /// something unparseable; throws a [PlatformException] when
  /// the image cannot be read or the build has no pipeline.
  static Future<FrameAnalysis?> analyzeImage(String imagePath) async {
    final Object? raw = await _channel.invokeMethod<Object?>(
      'analyzeImage',
      <String, Object?>{'imagePath': imagePath},
    );
    return FrameAnalysis.fromMap(raw);
  }
}
