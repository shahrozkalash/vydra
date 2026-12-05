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

  /// Opens [url] in the device browser (ACTION_VIEW on
  /// Android, UIApplication.open on iOS). Connect AI's "Get a
  /// free key" button uses it to reach Google AI Studio.
  Future<void> openUrl(String url) =>
      _methods.invokeMethod<void>('openUrl', {'url': url});

  /// Presents the platform share sheet carrying plain [text]
  /// (ACTION_SEND on Android, UIActivityViewController on iOS).
  /// The Simple Door's "Ask my AI" hand-off: the text is a fixed
  /// instruction plus the user's own words, addressed to whatever
  /// AI app the user picks in the sheet.
  Future<void> shareText(String text) =>
      _methods.invokeMethod<void>('shareText', {'text': text});

  /// Takes (and clears) the pending `vydra://plan` link the
  /// platform captured from a VIEW intent, if any. Android only:
  /// the plugin stashes the launching / new intent's data; iOS
  /// returns null (deep links arrive with the iOS build). Never
  /// throws — a missing plugin or platform error reads as "no
  /// link", so callers can poll this freely.
  Future<String?> takePendingPlanLink() async {
    try {
      return await _methods.invokeMethod<String>('takePendingPlanLink');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static void Function()? _planLinkHandler;
  static void Function(Map<dynamic, dynamic>)? _purchaseHandler;

  /// The channel carries exactly one method-call handler, so
  /// native→Dart nudges share a single dispatcher: `onPlanLink`
  /// (Simple Door) and `onPassPurchase` (Vydra Pass billing,
  /// M5) both arrive here and route to their registered slots.
  static void _installDispatcher() {
    _methods.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'onPlanLink') {
        _planLinkHandler?.call();
      } else if (call.method == 'onPassPurchase') {
        final void Function(Map<dynamic, dynamic>)? h = _purchaseHandler;
        final dynamic args = call.arguments;
        if (h != null && args is Map) {
          h(args);
        }
      }
      return null;
    });
  }

  static void _syncDispatcher() {
    if (_planLinkHandler == null && _purchaseHandler == null) {
      _methods.setMethodCallHandler(null);
    } else {
      _installDispatcher();
    }
  }

  /// Registers [handler] to be nudged when a `vydra://plan` link
  /// arrives while the app is running (Android onNewIntent). The
  /// handler should call [takePendingPlanLink] to consume the
  /// link — the stash is the single source of truth, so a nudge
  /// that lands while no editor is open is not lost: the link
  /// stays pending until some editor takes it. Pass null to
  /// unregister.
  void setPlanLinkHandler(void Function()? handler) {
    _planLinkHandler = handler;
    _syncDispatcher();
  }

  /// Registers the Vydra Pass purchase listener: the native
  /// billing layer calls `onPassPurchase` with the store-signed
  /// purchase data whenever a purchase completes or is
  /// restored. Pass null to unregister.
  static void setPurchaseHandler(
      void Function(Map<dynamic, dynamic>)? handler) {
    _purchaseHandler = handler;
    _syncDispatcher();
  }
}
