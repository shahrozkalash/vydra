import 'package:flutter/services.dart';
import 'aaf.dart';
import 'export_config.dart';
import 'export_validation.dart';
import 'timeline.dart';

class ExportCapabilities {
  const ExportCapabilities({
    required this.platform,
    required this.engineConfigured,
    this.videoCodecs = const [],
    this.audioCodecs = const [],
    this.supportsHdr = false,
    this.supportsAlpha = false,
    this.aafAvailable = false,
    this.alphaReason,
  });
  final String platform;
  final bool engineConfigured;
  final List<String> videoCodecs, audioCodecs;
  final bool supportsHdr, supportsAlpha;

  /// Whether an AAF converter is available: true when the native side
  /// reports one, or when a Dart-side [AafConverter] has been registered on
  /// [MobileVideoExporter]. AAF binary writing is never built into this
  /// package itself; see `src/aaf.dart`.
  final bool aafAvailable;

  /// Machine-readable reason alpha export is unavailable on this device
  /// (for example `no_alpha_capable_encoder`), or null when
  /// [supportsAlpha] is true.
  final String? alphaReason;

  factory ExportCapabilities.fromMap(Map<Object?, Object?> m) => ExportCapabilities(
    platform: m['platform'] as String? ?? 'unknown',
    engineConfigured: m['engineConfigured'] as bool? ?? false,
    videoCodecs: (m['videoCodecs'] as List? ?? []).cast<String>(),
    audioCodecs: (m['audioCodecs'] as List? ?? []).cast<String>(),
    supportsHdr: m['supportsHdr'] as bool? ?? false,
    supportsAlpha: m['supportsAlpha'] as bool? ?? false,
    aafAvailable: m['aafAvailable'] as bool? ?? false,
    alphaReason: m['alphaReason'] as String?,
  );

  ExportCapabilities copyWith({bool? aafAvailable}) => ExportCapabilities(
    platform: platform,
    engineConfigured: engineConfigured,
    videoCodecs: videoCodecs,
    audioCodecs: audioCodecs,
    supportsHdr: supportsHdr,
    supportsAlpha: supportsAlpha,
    aafAvailable: aafAvailable ?? this.aafAvailable,
    alphaReason: alphaReason,
  );
}

class ExportResult {
  const ExportResult({required this.jobId, required this.outputPath, required this.status});
  final String jobId, outputPath, status;
}

class MobileVideoExporter {
  static const _methods = MethodChannel('mobile_video_pro/export');
  static const _progress = EventChannel('mobile_video_pro/progress');

  /// The process-wide AAF converter registration, used by [exportAaf] when
  /// no per-call converter is given. Register a vetted implementation (a
  /// wrapper around an AAF library or an external conversion service) once,
  /// at app startup. Null means no converter: [exportAaf] then fails with
  /// [AafException] code `aaf_converter_not_registered`.
  static AafConverter? aafConverter;

  static void registerAafConverter(AafConverter? converter) {
    aafConverter = converter;
  }

  Stream<Map<Object?, Object?>> get progressEvents =>
      _progress.receiveBroadcastStream().map((e) => Map<Object?, Object?>.from(e as Map));

  Future<ExportCapabilities> getCapabilities() async {
    final result = await _methods.invokeMapMethod<Object?, Object?>('getCapabilities');
    var capabilities = ExportCapabilities.fromMap(result ?? const {});
    // A Dart-registered converter makes AAF available even when the native
    // side has no AAF writer of its own.
    if (!capabilities.aafAvailable && aafConverter != null) {
      capabilities = capabilities.copyWith(aafAvailable: true);
    }
    return capabilities;
  }

  Future<ExportResult> export(ExportConfig config) async {
    final issues = config.validate();
    final errors = issues.where((i) => i.severity == IssueSeverity.error).toList();
    if (errors.isNotEmpty) throw ExportValidationException(errors);
    final result = await _methods.invokeMapMethod<Object?, Object?>('export', config.toMap());
    if (result == null) throw StateError('Native export returned no result.');
    return ExportResult(
      jobId: result['jobId'] as String? ?? '',
      outputPath: result['outputPath'] as String? ?? config.outputPath,
      status: result['status'] as String? ?? 'unknown',
    );
  }

  Future<void> cancel(String jobId) =>
      _methods.invokeMethod<void>('cancel', {'jobId': jobId});

  /// Converts [timeline] to an [AafModel] and hands it to an [AafConverter]
  /// for binary AAF writing.
  ///
  /// Uses [converter] when given, otherwise the converter registered via
  /// [registerAafConverter]. With neither, throws an [AafException] with
  /// code `aaf_converter_not_registered` — this package never writes a fake
  /// or placeholder `.aaf` file. Returns the path the converter wrote.
  Future<String> exportAaf(SimpleTimeline timeline, String outputPath,
      {AafConverter? converter}) async {
    final effective = converter ?? aafConverter;
    if (effective == null) {
      throw const AafException(
        'aaf_converter_not_registered',
        'No AAF converter is registered. AAF is a binary interchange format; '
        'register a vetted AafConverter (for example a host-side pyaaf2 or '
        'OpenTimelineIO service) via MobileVideoExporter.registerAafConverter, '
        'or pass one to exportAaf.',
      );
    }
    final model = AafModel.fromTimeline(timeline);
    return effective.writeAaf(model, outputPath);
  }
}
