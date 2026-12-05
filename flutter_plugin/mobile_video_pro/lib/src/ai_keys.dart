import 'package:flutter/services.dart';

/// Keystore-backed storage for the user's own AI provider API
/// keys (Connect AI, Phase 8 revised).
///
/// On Android the native side encrypts each key with an
/// Android Keystore AES/GCM key before it touches
/// SharedPreferences, so the plaintext key never lands in
/// project JSON, plain preferences, or logs — it exists in
/// memory only while a request is being made, and it is only
/// ever sent to the provider the user connected. Disconnecting
/// wipes the stored ciphertext.
///
/// iOS returns "no key" until its build lands; reads never
/// throw, so callers can treat any platform problem as
/// "not connected".
class AiKeyStore {
  static const _methods = MethodChannel('mobile_video_pro/export');

  /// Encrypts and stores [key] for [provider] (e.g. 'gemini').
  Future<void> saveKey(String provider, String key) =>
      _methods.invokeMethod<void>(
          'saveAiKey', {'provider': provider, 'key': key});

  /// The stored key for [provider], or null when none is
  /// stored or the platform cannot provide one.
  Future<String?> readKey(String provider) async {
    try {
      return await _methods.invokeMethod<String>(
          'readAiKey', {'provider': provider});
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Wipes the stored key for [provider]. Never throws.
  Future<void> deleteKey(String provider) async {
    try {
      await _methods.invokeMethod<void>(
          'deleteAiKey', {'provider': provider});
    } on MissingPluginException {
      // Nothing stored on this platform.
    } on PlatformException {
      // Nothing stored on this platform.
    }
  }
}
