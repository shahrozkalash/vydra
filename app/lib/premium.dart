/// Vydra Pass — the premium core (M5).
///
/// A port of the toolbox licensing brain (tools/premium_tools.py)
/// onto the app's own storage, with the settled product rules
/// from AI_EDITOR_PRODUCT_PLAN.md:
///
/// - 15-day free trial, tied to the DEVICE, no card up front.
/// - After the trial, the user pays or the app is blocked on
///   that device (the plan doc's words). Projects and media are
///   never touched by any of this — only the app's own license
///   data.
/// - Manual editing is the free core during the trial; the
///   Pass-badged features (AI mode, volume envelope, beat pump,
///   DJ blend) are the premium heart.
/// - In store builds, Pass is sold through store billing; the
///   entitlement reads the store purchase data. Access cards
///   are promo / gift / support codes that grant time through
///   the same entitlement path — their codes are checked
///   online (server era); nothing here fake-accepts a code.
///
/// Storage: the whole state is one JSON blob kept in the
/// plugin's Keystore-encrypted license store and bound to the
/// device fingerprint. There is deliberately NO single
/// is_premium flag anywhere: status is re-derived from the
/// stored facts (trial start, purchase records, card grant) by
/// several routes, and different call sites use different
/// routes (see PremiumController).
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:mobile_video_pro/mobile_video_pro.dart';

/// Trial length, settled 2026-12-03 (was one month).
const int kTrialDays = 15;

/// The expected signing-certificate SHA-256 for the shield's
/// signature route (M5 P5). EMPTY in development: CI builds
/// are signed with a per-runner debug key, so pinning now
/// would false-positive every build. AT M6: set this to the
/// Play App Signing certificate's SHA-256 (Play Console →
/// Release → Setup → App signing), rebuild, and the signature
/// route becomes a real verdict — a build signed with any
/// other cert is treated as a modified copy. Until then the
/// route observes and records only, by design.
const String kSignaturePinSha256 = '';

const int kDayMs = 24 * 60 * 60 * 1000;

/// Play Store product IDs for Vydra Pass — the single constants
/// source the billing layer and the Premium screen both read.
/// The products themselves are created in Play Console at M6;
/// until the app is installed from Play, billing calls report
/// unavailable and the Premium screen says so in plain words.
class PassProducts {
  static const String monthly = 'vydra_pass_monthly';
  static const String yearly = 'vydra_pass_yearly';
  static const String lifetime = 'vydra_pass_lifetime';

  static const List<String> all = <String>[monthly, yearly, lifetime];
}

/// The entitlement kind a Pass product grants: subscriptions
/// renew (and can lapse), the lifetime product is permanent.
String passKindForProduct(String productId) =>
    productId == PassProducts.lifetime ? 'lifetime' : 'sub';

/// One Pass plan as display data for the Premium screen. Prices
/// are NOT hardcoded: the store purchase sheet shows the real
/// price in the user's currency when billing is live.
class PassPlanOption {
  const PassPlanOption({
    required this.productId,
    required this.name,
    required this.period,
    required this.blurb,
    required this.isSubscription,
  });

  final String productId;
  final String name;
  final String period;
  final String blurb;
  final bool isSubscription;
}

const List<PassPlanOption> kPassPlans = <PassPlanOption>[
  PassPlanOption(
    productId: PassProducts.monthly,
    name: 'Pass Monthly',
    period: 'per month',
    blurb: 'Everything unlocked, month to month.',
    isSubscription: true,
  ),
  PassPlanOption(
    productId: PassProducts.yearly,
    name: 'Pass Yearly',
    period: 'per year',
    blurb: 'Everything unlocked, one payment a year.',
    isSubscription: true,
  ),
  PassPlanOption(
    productId: PassProducts.lifetime,
    name: 'Pass Lifetime',
    period: 'one payment',
    blurb: 'Everything unlocked, forever. No renewals.',
    isSubscription: false,
  ),
];

/// The three entitlement states, mirroring premium_tools.
enum PremiumKind { premium, trial, blocked }

/// A store purchase record as kept in the license blob. A
/// record only ever lands here from store-signed purchase data
/// handed over by the billing layer — never from user input.
class StorePurchaseRecord {
  const StorePurchaseRecord({
    required this.productId,
    required this.kind,
    required this.orderId,
    required this.purchaseToken,
    required this.purchasedMs,
    required this.expiryMs,
    required this.active,
    required this.verifiedMs,
  });

  /// 'sub' or 'lifetime'.
  final String kind;
  final String productId;
  final String orderId;
  final String purchaseToken;
  final int purchasedMs;

  /// Subscription expiry as reported by the store, when known.
  final int? expiryMs;

  /// Whether the last billing query found this purchase owned
  /// and current.
  final bool active;

  /// When the billing layer last verified this record.
  final int verifiedMs;

  StorePurchaseRecord copyWith({bool? active, int? verifiedMs, int? expiryMs}) {
    return StorePurchaseRecord(
      productId: productId,
      kind: kind,
      orderId: orderId,
      purchaseToken: purchaseToken,
      purchasedMs: purchasedMs,
      expiryMs: expiryMs ?? this.expiryMs,
      active: active ?? this.active,
      verifiedMs: verifiedMs ?? this.verifiedMs,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'productId': productId,
        'kind': kind,
        'orderId': orderId,
        'purchaseToken': purchaseToken,
        'purchasedMs': purchasedMs,
        'expiryMs': expiryMs,
        'active': active,
        'verifiedMs': verifiedMs,
      };

  static StorePurchaseRecord? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final Map<dynamic, dynamic> m = raw as Map<dynamic, dynamic>;
    if (m['productId'] is! String || m['kind'] is! String) return null;
    return StorePurchaseRecord(
      productId: m['productId'] as String,
      kind: m['kind'] as String,
      orderId: m['orderId'] is String ? m['orderId'] as String : '',
      purchaseToken:
          m['purchaseToken'] is String ? m['purchaseToken'] as String : '',
      purchasedMs: m['purchasedMs'] is num ? (m['purchasedMs'] as num).toInt() : 0,
      expiryMs: m['expiryMs'] is num ? (m['expiryMs'] as num).toInt() : null,
      active: m['active'] == true,
      verifiedMs: m['verifiedMs'] is num ? (m['verifiedMs'] as num).toInt() : 0,
    );
  }
}

/// The stored entitlement facts. This is data, not a verdict:
/// the verdict is derived from it, by several routes, at the
/// places that need it.
class PremiumState {
  PremiumState({
    this.fingerprint,
    this.firstSeenMs,
    this.cardPremiumUntilMs,
    this.cardLast4,
    this.storePurchases = const <StorePurchaseRecord>[],
    this.lastNativeCheckMs,
    this.tamper = false,
    this.lastSignatureSha256,
    this.lastInstaller,
    this.integrityState,
  });

  /// Device fingerprint this state belongs to (null until the
  /// platform provides one).
  String? fingerprint;

  /// When the trial clock started on this device. Written once,
  /// never moved.
  int? firstSeenMs;

  /// Card-granted premium expiry. Set ONLY by a verified grant
  /// (the online code check, server era) — the same entitlement
  /// path store purchases land in.
  int? cardPremiumUntilMs;

  String? cardLast4;

  List<StorePurchaseRecord> storePurchases;

  /// Stamp of the last native re-derivation (the delayed shield
  /// route).
  int? lastNativeCheckMs;

  /// A confirmed tamper verdict replaced the license data with
  /// this tombstone. Projects and media are never touched.
  bool tamper;

  /// Shield observations (M5 P5): the signing cert and
  /// installer seen at the last shield check, plus the
  /// integrity state ('unavailable' until the Play project
  /// exists at M6). Observations, not entitlements — the
  /// verdict logic reads them against the pin.
  String? lastSignatureSha256;
  String? lastInstaller;
  String? integrityState;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'v': 1,
        'fingerprint': fingerprint,
        'firstSeenMs': firstSeenMs,
        'cardPremiumUntilMs': cardPremiumUntilMs,
        'cardLast4': cardLast4,
        'storePurchases': <Map<String, dynamic>>[
          for (final StorePurchaseRecord p in storePurchases) p.toJson(),
        ],
        'lastNativeCheckMs': lastNativeCheckMs,
        'tamper': tamper,
        'lastSignatureSha256': lastSignatureSha256,
        'lastInstaller': lastInstaller,
        'integrityState': integrityState,
      };

  static PremiumState fromJson(Map<String, dynamic> m) {
    final List<StorePurchaseRecord> purchases = <StorePurchaseRecord>[];
    final dynamic rawList = m['storePurchases'];
    if (rawList is List) {
      for (final dynamic raw in rawList) {
        final StorePurchaseRecord? p = StorePurchaseRecord.fromJson(raw);
        if (p != null) purchases.add(p);
      }
    }
    return PremiumState(
      fingerprint: m['fingerprint'] is String ? m['fingerprint'] as String : null,
      firstSeenMs: m['firstSeenMs'] is num ? (m['firstSeenMs'] as num).toInt() : null,
      cardPremiumUntilMs: m['cardPremiumUntilMs'] is num
          ? (m['cardPremiumUntilMs'] as num).toInt()
          : null,
      cardLast4: m['cardLast4'] is String ? m['cardLast4'] as String : null,
      storePurchases: purchases,
      lastNativeCheckMs: m['lastNativeCheckMs'] is num
          ? (m['lastNativeCheckMs'] as num).toInt()
          : null,
      tamper: m['tamper'] == true,
      lastSignatureSha256: m['lastSignatureSha256'] is String
          ? m['lastSignatureSha256'] as String
          : null,
      lastInstaller: m['lastInstaller'] is String
          ? m['lastInstaller'] as String
          : null,
      integrityState: m['integrityState'] is String
          ? m['integrityState'] as String
          : null,
    );
  }
}

/// The derived entitlement verdict for one moment in time.
class PremiumStatus {
  const PremiumStatus({
    required this.kind,
    required this.daysLeft,
    required this.premiumUntilMs,
    required this.tamper,
  });

  final PremiumKind kind;

  /// Whole days left of premium or trial (ceil), 0 when
  /// blocked, null for a lifetime Pass.
  final int? daysLeft;

  final int? premiumUntilMs;
  final bool tamper;

  bool get isPremium => kind == PremiumKind.premium;
  bool get isTrial => kind == PremiumKind.trial;
  bool get isBlocked => kind == PremiumKind.blocked;

  /// Premium features are open during the trial and for Pass
  /// holders; they lock when the trial ends without a Pass.
  bool get featuresOpen => kind != PremiumKind.blocked;

  /// The status line shown in plain words (Premium screen,
  /// app-bar chip).
  String get statusLine {
    if (tamper) return 'Modified copy';
    switch (kind) {
      case PremiumKind.premium:
        return 'Vydra Pass active';
      case PremiumKind.trial:
        return 'Trial: $daysLeft ${daysLeft == 1 ? 'day' : 'days'} left';
      case PremiumKind.blocked:
        return 'Trial ended';
    }
  }
}

/// The entitlement derivation — a direct port of
/// premium_tools._status_info: a live card grant or store
/// entitlement wins; else the device trial window; else
/// blocked.
PremiumStatus derivePremiumStatus(PremiumState s, int nowMs) {
  if (s.tamper) {
    return const PremiumStatus(
      kind: PremiumKind.blocked,
      daysLeft: 0,
      premiumUntilMs: null,
      tamper: true,
    );
  }
  int? until = s.cardPremiumUntilMs;
  bool lifetime = false;
  bool subLive = false;
  for (final StorePurchaseRecord p in s.storePurchases) {
    if (!p.active) continue;
    if (p.kind == 'lifetime') {
      lifetime = true;
    } else if (p.expiryMs == null || p.expiryMs! > nowMs) {
      // A subscription the store reports owned and current is
      // a live entitlement; its expiry, when the store reports
      // one, extends the premium horizon.
      subLive = true;
      if (p.expiryMs != null && (until == null || p.expiryMs! > until)) {
        until = p.expiryMs;
      }
    }
  }
  if (lifetime) {
    return const PremiumStatus(
      kind: PremiumKind.premium,
      daysLeft: null,
      premiumUntilMs: null,
      tamper: false,
    );
  }
  if (subLive || (until != null && until > nowMs)) {
    final bool dated = until != null && until > nowMs;
    return PremiumStatus(
      kind: PremiumKind.premium,
      daysLeft: dated ? ((until! - nowMs) / kDayMs).ceil() : null,
      premiumUntilMs: dated ? until : null,
      tamper: false,
    );
  }
  final int? firstSeen = s.firstSeenMs;
  if (firstSeen == null) {
    return const PremiumStatus(
      kind: PremiumKind.trial,
      daysLeft: kTrialDays,
      premiumUntilMs: null,
      tamper: false,
    );
  }
  if (nowMs < firstSeen + kTrialDays * kDayMs) {
    return PremiumStatus(
      kind: PremiumKind.trial,
      daysLeft: ((firstSeen + kTrialDays * kDayMs - nowMs) / kDayMs).ceil(),
      premiumUntilMs: null,
      tamper: false,
    );
  }
  return const PremiumStatus(
    kind: PremiumKind.blocked,
    daysLeft: 0,
    premiumUntilMs: null,
    tamper: false,
  );
}

/// Card code helpers — the toolbox format: exactly 12 digits,
/// spaces and dashes allowed as separators, shown 4-4-4.
String? normalizeCardCode(String input) {
  final String compact = input.replaceAll(' ', '').replaceAll('-', '');
  if (compact.length != 12) return null;
  for (final int unit in compact.codeUnits) {
    if (unit < 0x30 || unit > 0x39) return null;
  }
  return compact;
}

/// Why [input] is not a well-formed card code, or null when it
/// is. Plain words for the redeem field.
String? cardCodeFormatError(String input) {
  final String compact = input.replaceAll(' ', '').replaceAll('-', '');
  if (compact.isEmpty) return 'Enter the 12-digit code from your card.';
  for (final int unit in compact.codeUnits) {
    if (unit < 0x30 || unit > 0x39) {
      return 'Card codes are numbers only — check the code and try again.';
    }
  }
  if (compact.length != 12) {
    return 'That code has ${compact.length} digits — a Vydra card code has 12.';
  }
  return null;
}

String formatCardCode(String compact) {
  if (compact.length != 12) return compact;
  return '${compact.substring(0, 4)} ${compact.substring(4, 8)} '
      '${compact.substring(8, 12)}';
}

/// Owns the stored entitlement state and every derivation
/// route over it. Deliberately not a flag: each gate in the
/// app calls one of the routes below, and the routes re-derive
/// from the stored facts (or from a fresh native read) rather
/// than trusting a cached boolean.
class PremiumController extends ChangeNotifier {
  PremiumController._();

  static final PremiumController instance = PremiumController._();

  final LicenseChannel _channel = LicenseChannel();

  PremiumState _state = PremiumState();
  bool _loaded = false;
  String? _fingerprint;

  bool get loaded => _loaded;
  PremiumState get state => _state;

  int get _nowMs => DateTime.now().millisecondsSinceEpoch;

  /// Loads the stored state (starting the device trial on
  /// first launch) — called from the project list and again
  /// from the editor, so the facts are re-read on more than
  /// one route into the app.
  Future<void> load() async {
    _fingerprint ??= await _channel.deviceFingerprint();
    final PremiumState stored = await _readStored();
    if (stored.fingerprint != null &&
        _fingerprint != null &&
        stored.fingerprint != _fingerprint) {
      // Records belong to a device fingerprint, as in the
      // toolbox store: a blob naming a different device is not
      // honoured here. (On one physical device the Keystore
      // blob cannot move at all — decryption fails first; this
      // covers an ANDROID_ID change.)
      _state = PremiumState(fingerprint: _fingerprint);
    } else {
      _state = stored;
      _state.fingerprint ??= _fingerprint;
    }
    if (!_state.tamper && _state.firstSeenMs == null) {
      _state.firstSeenMs = _nowMs;
      await _save();
    }
    _loaded = true;
    notifyListeners();
    _wireBilling();
    // Shield (M5 P5): observe at startup, and schedule the
    // delayed re-check — the scattered-verification design
    // wants a verdict that also lands AFTER the session has
    // been running a while, not only at launch.
    runShieldCheck();
    Timer(const Duration(seconds: 45), () {
      runShieldCheck();
    });
  }

  /// The shield check (M5 P5, SAFE response level): pulls the
  /// native observations (signing cert, installer, integrity
  /// state), records them in the license state, stamps the
  /// native-check time, and evaluates the verdict. A tamper
  /// verdict requires POSITIVE evidence: a configured pin AND
  /// an observed signature that differs from it. With no pin
  /// (development, until M6) or no observation, nothing locks —
  /// an unavailable verdict never punishes the user. On a
  /// verdict, the response is the settled safe one: the
  /// license data becomes a tombstone (premium locks + the
  /// "modified copy" screen); projects and media are never
  /// touched.
  Future<void> runShieldCheck() async {
    if (!_loaded) return;
    final ShieldReport? report = await _channel.shieldReport();
    if (report == null) return;
    _state.lastSignatureSha256 = report.signatureSha256;
    _state.lastInstaller = report.installerPackage;
    _state.integrityState = report.integrity;
    _state.lastNativeCheckMs = _nowMs;
    await _save();
    notifyListeners();
    if (kSignaturePinSha256.isNotEmpty &&
        report.signatureSha256 != null &&
        report.signatureSha256 != kSignaturePinSha256) {
      await markTamperConfirmed();
    }
  }

  Future<PremiumState> _readStored() async {
    final String? raw = await _channel.loadBlob();
    if (raw == null || raw.isEmpty) return PremiumState();
    try {
      final dynamic decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return PremiumState.fromJson(decoded);
      }
    } on FormatException {
      // A corrupt blob reads as no state, never as premium.
    }
    return PremiumState();
  }

  Future<void> _save() async {
    _state.fingerprint ??= _fingerprint;
    await _channel.saveBlob(jsonEncode(_state.toJson()));
  }

  // --- Derivation routes (different call sites use different
  // routes, per the shield design — no single switch). ---

  /// Route A+B over the in-memory facts: card/store
  /// entitlement, then the trial window. Used by the Premium
  /// screen, the app-bar chip and the audio panels.
  PremiumStatus statusNow() => derivePremiumStatus(_state, _nowMs);

  /// Route B only: is a Pass entitlement (card grant or store
  /// purchase) live right now, ignoring the trial? Used where
  /// the question is specifically "does this user hold a
  /// Pass" (e.g. the Vydra AI Pass quota tier).
  bool passEntitlementLive() {
    final PremiumStatus s = derivePremiumStatus(_state, _nowMs);
    return s.isPremium;
  }

  /// Route A only: the trial window, re-derived from the
  /// stored first-seen stamp. Used by the door's plan gate.
  bool trialWindowOpen() {
    final int? firstSeen = _state.firstSeenMs;
    if (firstSeen == null) return true;
    return _nowMs < firstSeen + kTrialDays * kDayMs;
  }

  /// Features are open when either route grants them: a live
  /// Pass, or an open trial window.
  bool featuresOpenNow() => passEntitlementLive() || trialWindowOpen();

  /// Route C — the delayed/native route: re-reads the blob
  /// from the protected store, re-derives, and stamps the
  /// check. Called at scattered moments (editor open, before
  /// export, before a plan applies) and whenever the last
  /// stamp is more than a day old.
  Future<PremiumStatus> nativeRecheck() async {
    final PremiumState stored = await _readStored();
    if (stored.fingerprint == null || _fingerprint == null ||
        stored.fingerprint == _fingerprint) {
      _state = stored;
      _state.fingerprint ??= _fingerprint;
    }
    _state.lastNativeCheckMs = _nowMs;
    await _save();
    notifyListeners();
    return statusNow();
  }

  bool get nativeCheckStale {
    final int? stamp = _state.lastNativeCheckMs;
    if (stamp == null) return true;
    return _nowMs - stamp > kDayMs;
  }

  // --- Mutations (each persists through the protected store) ---

  /// Records store purchase data handed over by the billing
  /// layer. This is the ONLY way store entitlements enter the
  /// state — from store-signed purchase data, never from user
  /// input.
  Future<void> recordStorePurchases(List<StorePurchaseRecord> purchases) async {
    _state.storePurchases = purchases;
    await _save();
    notifyListeners();
  }

  bool _billingWired = false;

  /// Converts store-signed billing data into a state record.
  StorePurchaseRecord _recordFromBilling(BillingPurchaseData d) {
    return StorePurchaseRecord(
      productId: d.productId,
      kind: passKindForProduct(d.productId),
      orderId: d.orderId ?? '',
      purchaseToken: d.purchaseToken,
      purchasedMs: d.purchaseTimeMs,
      expiryMs: null,
      active: true,
      verifiedMs: _nowMs,
    );
  }

  /// Wires the billing layer's purchase listener (once) and
  /// kicks a silent restore, so a Pass bought on this Play
  /// account is honoured without the user doing anything.
  /// Failures are silent by design: on a sideloaded build
  /// billing is simply unavailable and the stored facts stay
  /// exactly as they were.
  void _wireBilling() {
    if (_billingWired) return;
    _billingWired = true;
    PassBilling.instance.setPurchaseListener(_onBillingPurchase);
    refreshFromStore();
  }

  Future<void> _onBillingPurchase(BillingPurchaseData data) async {
    final List<StorePurchaseRecord> next = <StorePurchaseRecord>[
      for (final StorePurchaseRecord r in _state.storePurchases)
        if (r.productId != data.productId ||
            r.purchaseToken != data.purchaseToken)
          r,
      _recordFromBilling(data),
    ];
    await recordStorePurchases(next);
  }

  /// Re-reads the purchases the Play account currently owns
  /// and replaces the stored set with that truth: a
  /// subscription that lapsed or was refunded stops counting.
  /// A null restore (billing unavailable) changes nothing.
  Future<void> refreshFromStore() async {
    final List<BillingPurchaseData>? restored =
        await PassBilling.instance.restore();
    if (restored == null) return;
    await recordStorePurchases(<StorePurchaseRecord>[
      for (final BillingPurchaseData d in restored) _recordFromBilling(d),
    ]);
  }

  /// Records a verified card grant (online check, server era)
  /// through the same entitlement path.
  Future<void> recordCardGrant(int premiumUntilMs, String last4) async {
    _state.cardPremiumUntilMs = premiumUntilMs;
    _state.cardLast4 = last4;
    await _save();
    notifyListeners();
  }

  /// The tamper response (shield, SAFE level): the license
  /// data is replaced by a tombstone; user projects and media
  /// are never touched. A reinstall clears app data and with
  /// it the tombstone — exactly the "reinstall from the store
  /// to continue" remedy the screen offers.
  Future<void> markTamperConfirmed() async {
    _state = PremiumState(fingerprint: _fingerprint, tamper: true);
    await _save();
    notifyListeners();
  }
}
