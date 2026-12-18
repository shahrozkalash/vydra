import 'package:flutter/services.dart';

import 'publisher.dart';

/// Store-signed purchase data for one Vydra Pass product, as
/// reported by the Play Billing layer (M5). This is the ONLY
/// shape from which the app may derive a store entitlement:
/// product id, order id and purchase token all come from
/// Google Play's signed purchase record, never from user
/// input.
class BillingPurchaseData {
  const BillingPurchaseData({
    required this.productId,
    this.orderId,
    required this.purchaseToken,
    required this.purchaseTimeMs,
  });

  final String productId;
  final String? orderId;
  final String purchaseToken;
  final int purchaseTimeMs;

  static BillingPurchaseData? fromMap(Map<dynamic, dynamic> map) {
    final String? productId = map['productId'] as String?;
    final String? token = map['purchaseToken'] as String?;
    final int purchaseTimeMs =
        (map['purchaseTimeMs'] as num?)?.toInt() ?? 0;
    // Fail closed (fixed 2026-12-18): an empty product/token or
    // a missing purchase time is not purchase data and must
    // never become an entitlement record.
    if (productId == null || productId.trim().isEmpty) return null;
    if (token == null || token.trim().isEmpty) return null;
    if (purchaseTimeMs <= 0) return null;
    return BillingPurchaseData(
      productId: productId,
      orderId: map['orderId'] as String?,
      purchaseToken: token,
      purchaseTimeMs: purchaseTimeMs,
    );
  }
}

/// Whether the store billing service is usable on this
/// install. On a sideloaded build (no Play Store install)
/// this is honestly `available: false`.
class BillingAvailability {
  const BillingAvailability({required this.available, this.code});

  final bool available;
  final int? code;
}

/// One Pass product as the store describes it: the title and
/// formatted price come from Play, never from the app.
class PassProductInfo {
  const PassProductInfo({
    required this.productId,
    required this.title,
    this.priceLabel,
    required this.isSub,
  });

  final String productId;
  final String title;
  final String? priceLabel;
  final bool isSub;
}

/// The Dart facade over the native Play Billing layer.
///
/// Code-complete and honestly inert until the app is installed
/// from the Play Store (there is no listing yet): [status]
/// reports unavailable, [products] is empty, [buy] returns a
/// plain-words error string, and [restore] returns null. The
/// Premium screen turns those into the plain message "Pass
/// purchases open when Vydra reaches the Play Store" instead
/// of a cryptic failure.
class PassBilling {
  PassBilling._();

  static final PassBilling instance = PassBilling._();

  static const MethodChannel _methods =
      MethodChannel('mobile_video_pro/export');

  /// Completed purchases arrive here (registered once by the
  /// app's PremiumController): the native layer pushes the
  /// store-signed purchase data the moment Play confirms a
  /// purchase. Cancellations and errors are not purchases and
  /// never reach the listener.
  void setPurchaseListener(void Function(BillingPurchaseData) listener) {
    MobileVideoPublisher.setPurchaseHandler(
      (Map<dynamic, dynamic> map) {
        if (map['state'] != 'purchased') return;
        final BillingPurchaseData? data = BillingPurchaseData.fromMap(map);
        if (data != null) listener(data);
      },
    );
  }

  Future<BillingAvailability> status() async {
    try {
      final Map<dynamic, dynamic>? r =
          await _methods.invokeMapMethod<dynamic, dynamic>('billingStatus');
      return BillingAvailability(
        available: r?['available'] == true,
        code: (r?['code'] as num?)?.toInt(),
      );
    } on PlatformException {
      return const BillingAvailability(available: false);
    } on MissingPluginException {
      return const BillingAvailability(available: false);
    }
  }

  /// The store's titles/prices for the Pass products. Empty
  /// when billing is unavailable or the products do not exist
  /// in the store yet.
  Future<List<PassProductInfo>> products({
    required List<String> subIds,
    required String lifetimeId,
  }) async {
    try {
      final List<dynamic>? r = await _methods.invokeListMethod<dynamic>(
        'billingProducts',
        <String, dynamic>{'subIds': subIds, 'lifetimeId': lifetimeId},
      );
      if (r == null) return const <PassProductInfo>[];
      return <PassProductInfo>[
        for (final dynamic e in r)
          if (e is Map)
            PassProductInfo(
              productId: e['productId'] as String? ?? '',
              title: e['title'] as String? ?? '',
              priceLabel: e['priceLabel'] as String?,
              isSub: e['isSub'] == true,
            ),
      ];
    } on PlatformException {
      return const <PassProductInfo>[];
    } on MissingPluginException {
      return const <PassProductInfo>[];
    }
  }

  /// Opens the Play purchase sheet for [productId]. Returns
  /// null when the sheet opened (the entitlement then arrives
  /// via the purchase listener, from store-signed data), or a
  /// plain-words reason when it could not.
  Future<String?> buy(String productId, {required bool isSub}) async {
    try {
      await _methods.invokeMethod<void>(
        'billingBuy',
        <String, dynamic>{'productId': productId, 'isSub': isSub},
      );
      return null;
    } on PlatformException catch (e) {
      return e.message ?? 'The Play Store is not available here.';
    } on MissingPluginException {
      return 'The Play Store is not available here.';
    }
  }

  /// The purchases this Play account currently owns — the
  /// restore path. Null when billing is unavailable (nothing
  /// can be said either way); an empty list is a definitive
  /// "no Pass purchase on this account".
  Future<List<BillingPurchaseData>?> restore() async {
    try {
      final List<dynamic>? r =
          await _methods.invokeListMethod<dynamic>('billingRestore');
      if (r == null) return null;
      return <BillingPurchaseData>[
        for (final dynamic e in r)
          if (e is Map && BillingPurchaseData.fromMap(e) != null)
            BillingPurchaseData.fromMap(e)!,
      ];
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}
