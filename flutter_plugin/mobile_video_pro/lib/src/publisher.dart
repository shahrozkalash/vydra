import 'package:flutter/services.dart';

/// Result of a successful [MobileVideoPublisher.publishToGallery] call.
class PublishResult {
  const PublishResult({required this.path, required this.status, this.location});

  /// The local file path that was published.
  final String path;

  /// Always `published` for a successful call.
  final String status;

  /// Where the file landed: a MediaStore content URI on Android, or the
  /// Photos asset's local identifier on iOS. May be null if the platform
  /// did not report one.
  final String? location;
}

/// Publishes finished renders out of the app's sandbox: into the system
/// media library (gallery) or into the platform share sheet.
///
/// This is deliberately *not* social-network publishing: uploading to
/// TikTok/Meta/YouTube requires those platforms' approved APIs, OAuth scopes
/// and app review, and stays the host app's job.
///
/// Failures surface as [PlatformException]s whose `code` is stable and
/// machine-readable: `input_missing` (no file at the path),
/// `publish_permission_denied` (the user denied media-library access),
/// `publish_failed` / `share_failed` (anything else, message has details).
class MobileVideoPublisher {
  static const _methods = MethodChannel('mobile_video_pro/export');

  /// Copies the video at [path] into the device media library
  /// (MediaStore Movies on Android, the Photos library on iOS).
  Future<PublishResult> publishToGallery(String path) async {
    final result =
        await _methods.invokeMapMethod<Object?, Object?>('publishToGallery', {'path': path});
    if (result == null) throw StateError('Native publish returned no result.');
    return PublishResult(
      path: result['path'] as String? ?? path,
      status: result['status'] as String? ?? 'unknown',
      location: result['location'] as String?,
    );
  }

  /// Presents the platform share sheet for the file at [path]
  /// (ACTION_SEND chooser on Android, UIActivityViewController on iOS).
  /// The future completes once the sheet has been presented, not when the
  /// user picks a destination.
  Future<void> shareFile(String path) =>
      _methods.invokeMethod<void>('shareFile', {'path': path});
}
