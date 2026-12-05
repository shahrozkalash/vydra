import 'native_media.dart';

/// Background-job foreground service controls (M4, AI Studio
/// jobs): the Android side is JobService, a dataSync foreground
/// service that keeps the app process alive while a long export
/// runs as a background job, shows its progress in an ongoing
/// notification, and posts the completion notification
/// ("Your edit is ready" / "Your edit couldn't be finished" —
/// the toolbox job_tools.py titles).
///
/// The service does no work itself — the export runs in the app
/// exactly as a foreground export does. HONEST LIMITS: the
/// plugin is not ActivityAware, so it cannot request the
/// Android 13+ notification permission; notifications appear
/// only when the user has allowed them for the app in system
/// settings (the in-app job list always shows the truth).
/// iOS refuses every call with `jobs_not_supported`.
class MobileVideoJobs {
  const MobileVideoJobs._();

  /// Starts the foreground service with an indeterminate
  /// progress notification.
  static Future<void> start({
    required String title,
    required String text,
  }) async {
    await MobileVideoNative.invokeRaw(
      'startJobService',
      <String, Object?>{'title': title, 'text': text, 'progress': -1},
    );
  }

  /// Updates the ongoing notification. [progress] is 0..1, or
  /// null for indeterminate.
  static Future<void> update({
    required String text,
    double? progress,
  }) async {
    await MobileVideoNative.invokeRaw(
      'updateJobService',
      <String, Object?>{
        'text': text,
        'progress':
            progress == null ? -1 : (progress * 100).round().clamp(0, 100),
      },
    );
  }

  /// Posts the completion notification and stops the service.
  static Future<void> finish({
    required bool success,
    required String text,
  }) async {
    await MobileVideoNative.invokeRaw(
      'finishJobService',
      <String, Object?>{'success': success, 'text': text},
    );
  }
}
