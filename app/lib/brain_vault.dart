/// Brain weight protection — Dart side (design + loader contract).
///
/// Brains ship as encrypted packs (assets/models/<brain>.vbrn,
/// AES-256-GCM, see tools/brain_protect/BRAIN_PROTECTION.md), NOT as
/// base64 ONNX. Dart never sees plaintext weights and never writes a
/// model file: it hands the pack asset name to the native vault,
/// which decrypts in memory and creates the ORT session from bytes.
///
/// Migration from the current route (main.dart _finderModelPath /
/// _enhancerModelPath, base64 asset -> plaintext cache file):
///   1. CI packs each brain with brain_pack.py (watermark embedded,
///      native share + signing cert from secrets) and bundles the
///      .vbrn as the asset; the .b64 assets leave pubspec.
///   2. Native calls that today take modelPath take brainId instead;
///      MobileVideoProPlugin resolves brainId -> BrainVault session
///      (cached per brainId, like enhancerSessionFor today).
///   3. First launch after upgrade deletes the old plaintext cache
///      models (cache/models/*.onnx) so no extractable copy remains.
///   4. kSignaturePinSha256 (premium.dart) is set to the same cert
///      the packs were sealed for: a re-signed clone trips the
///      shield and cannot decrypt brains. Until M6 (debug signing),
///      packs are sealed per debug cert or brains stay disabled in
///      that build — the vault fails closed on an unset share.
///
/// This file is the contract only; wiring main.dart/plugin call
/// sites is the migration round above (needs CI compile + Oppo
/// proof, and must not ride along with held bundles).
library;

import 'package:flutter/services.dart';

/// A bundled, encrypted brain. [asset] is the .vbrn pack path;
/// [brainId] must match the id sealed inside the pack header.
class BrainPack {
  const BrainPack(this.brainId, this.asset);

  final String brainId;
  final String asset;

  static const BrainPack finder =
      BrainPack('finder', 'assets/models/custom_subject_finder.vbrn');
  static const BrainPack enhancer =
      BrainPack('enhancer', 'assets/models/custom_quality_enhancer.vbrn');
}

/// Native vault channel. Returns true when the brain session is
/// loaded (decrypted in native memory); throws PlatformException
/// with code BRAIN_LOCKED when the share/cert does not open the
/// pack — callers treat that like today's "no enhancer" fallback,
/// never as a crash, and never fall back to a plaintext model.
class BrainVaultChannel {
  BrainVaultChannel([MethodChannel? channel])
      : _channel = channel ?? const MethodChannel('vydra/brain_vault');

  final MethodChannel _channel;

  Future<bool> loadBrain(BrainPack pack) async {
    final bool? ok = await _channel.invokeMethod<bool>('loadBrain', {
      'brainId': pack.brainId,
      'asset': pack.asset,
    });
    return ok ?? false;
  }

  Future<void> releaseBrain(String brainId) =>
      _channel.invokeMethod<void>('releaseBrain', {'brainId': brainId});
}
