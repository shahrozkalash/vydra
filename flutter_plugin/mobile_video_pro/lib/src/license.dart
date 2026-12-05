import 'package:flutter/services.dart';

/// Protected license store + device binding for Vydra Pass (M5).
///
/// The entitlement state (trial start, store purchases, card
/// grants) is a single opaque blob owned by the Dart premium
/// core. On Android the native side encrypts it with the same
/// Android Keystore AES/GCM key as the Connect AI key store
/// before it touches SharedPreferences, so the stored state is
/// not a plain flag in a writable file: editing the preferences
/// breaks decryption and the blob reads back as "no state",
/// never as premium. The blob is also bound to a device
/// fingerprint (a SHA-256 of the device's ANDROID_ID and the
/// app package) computed natively; the Dart core refuses to
/// honour a blob whose fingerprint names a different device.
///
/// iOS returns "no state" / no fingerprint until its build
/// lands; reads never throw, so callers can treat any platform
/// problem as "no stored state".
class LicenseChannel {
  static const _methods = MethodChannel('mobile_video_pro/export');

  /// The decrypted license blob, or null when none is stored,
  /// the stored copy is corrupt, or the platform cannot
  /// provide one.
  Future<String?> loadBlob() async {
    try {
      return await _methods.invokeMethod<String>('licenseLoad');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Encrypts and stores [blob]. Returns false when the
  /// platform could not store it.
  Future<bool> saveBlob(String blob) async {
    try {
      await _methods.invokeMethod<void>('licenseSave', {'blob': blob});
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Wipes the stored license blob (the app's own license data
  /// only — never user projects or media). Never throws.
  Future<void> wipeBlob() async {
    try {
      await _methods.invokeMethod<void>('licenseWipe');
    } on MissingPluginException {
      // Nothing stored on this platform.
    } on PlatformException {
      // Nothing stored on this platform.
    }
  }

  /// The device fingerprint the license blob binds to, or null
  /// when the platform cannot provide one.
  Future<String?> deviceFingerprint() async {
    try {
      return await _methods.invokeMethod<String>('deviceFingerprint');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Shield observations (M5 P5): this build's signing-cert
  /// SHA-256, its installer package, and the integrity state
  /// ('unavailable' until a Play project exists at M6). Any
  /// field may be null; a null report means the platform could
  /// not observe. Never throws.
  Future<ShieldReport?> shieldReport() async {
    try {
      final Object? raw =
          await _methods.invokeMethod<Object?>('shieldReport');
      if (raw is Map) {
        return ShieldReport(
          signatureSha256: raw['signatureSha256'] as String?,
          installerPackage: raw['installerPackage'] as String?,
          integrity: raw['integrity'] as String? ?? 'unavailable',
        );
      }
      return null;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}

/// One shield observation set (see [LicenseChannel.shieldReport]).
class ShieldReport {
  const ShieldReport({
    required this.signatureSha256,
    required this.installerPackage,
    required this.integrity,
  });

  final String? signatureSha256;
  final String? installerPackage;

  /// 'unavailable' until the Play Integrity project exists
  /// (M6); later 'pass' / 'fail' / 'error'.
  final String integrity;
}
