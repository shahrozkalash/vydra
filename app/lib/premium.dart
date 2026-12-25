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

import 'ad_unlock.dart';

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
/// Only the three known product IDs grant anything — any other
/// product id (a different in-app product, a forged record, a
/// fake-store purchase) is not a Pass. Fail closed, fixed
/// 2026-12-18: this used to map every non-lifetime id to a
/// subscription, so any product at all counted as premium.
String passKindForProduct(String productId) =>
    productId == PassProducts.lifetime ? 'lifetime' : 'sub';

bool isPassProductId(String productId) =>
    PassProducts.all.contains(productId);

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
    this.lastSeenMs,
    this.cardPremiumUntilMs,
    this.cardLast4,
    this.storePurchases = const <StorePurchaseRecord>[],
    this.lastNativeCheckMs,
    this.tamper = false,
    this.lastSignatureSha256,
    this.lastInstaller,
    this.integrityState,
    this.adUnlockCap = const AdUnlockCapState(),
  });

  /// Device fingerprint this state belongs to (null until the
  /// platform provides one).
  String? fingerprint;

  /// When the trial clock started on this device. Written once,
  /// never moved.
  int? firstSeenMs;

  /// High-water mark of the wall clock (fixed 2026-12-18): the
  /// latest time this state has ever observed. Derivation uses
  /// max(now, lastSeenMs), so setting the phone clock back
  /// cannot stretch the trial or a card grant — time only ever
  /// moves forward in here.
  int? lastSeenMs;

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

  /// Rewarded-ad daily-cap counter (2026-12-25): how many
  /// one-tool 10-minute ad unlocks were granted today, and when. It rides
  /// in this same Keystore-encrypted blob so it survives app
  /// restarts and cannot be reset by clearing a plain prefs
  /// file. It is NOT an entitlement — Pass/trial derivation
  /// never reads it, and a corrupt value only refuses ad
  /// unlocks (fail closed, see AdUnlockCapState.fromJson).
  AdUnlockCapState adUnlockCap;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'v': 1,
        'fingerprint': fingerprint,
        'firstSeenMs': firstSeenMs,
        'lastSeenMs': lastSeenMs,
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
        'adUnlockCap': adUnlockCap.toJson(),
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
      lastSeenMs: m['lastSeenMs'] is num ? (m['lastSeenMs'] as num).toInt() : null,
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
      // Missing in pre-ad-unlock blobs: a fresh counter. Present
      // but malformed: corrupt, grants nothing (fail closed).
      adUnlockCap: AdUnlockCapState.fromJson(m['adUnlockCap']),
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

/// Whether a stored purchase record may count as an
/// entitlement at all (fail closed, fixed 2026-12-18). A
/// record counts only when it names a known Pass product,
/// its kind matches that product, it carries a non-empty
/// store purchase token, and its purchase/verification stamps
/// are real and not from the future (one day of clock skew
/// allowed). Before this, ANY active record — unknown
/// product, empty token, zero stamps, kind 'lifetime' on a
/// subscription product — derived as premium forever.
///
/// What this cannot do: prove the token is genuinely
/// store-signed. That needs the Play public key / server
/// verification at M6; until then the Keystore-encrypted blob
/// is the barrier, and a patched client remains out of scope
/// for local checks (the shield's signature pin is the M6
/// answer there too).
bool isValidStorePurchase(StorePurchaseRecord p, int nowMs) {
  if (!p.active) return false;
  if (!isPassProductId(p.productId)) return false;
  if (p.kind != passKindForProduct(p.productId)) return false;
  if (p.purchaseToken.trim().isEmpty) return false;
  final int skewLimit = nowMs + kDayMs;
  if (p.purchasedMs <= 0 || p.purchasedMs > skewLimit) return false;
  if (p.verifiedMs <= 0 || p.verifiedMs > skewLimit) return false;
  if (p.expiryMs != null && p.expiryMs! <= p.purchasedMs) return false;
  return true;
}

/// The entitlement derivation — a direct port of
/// premium_tools._status_info: a live card grant or store
/// entitlement wins; else the device trial window; else
/// blocked. [nowMs] should already be the high-water time
/// (see PremiumState.lastSeenMs); the controller guarantees
/// that, pure callers pass the time they mean.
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
    if (!isValidStorePurchase(p, nowMs)) continue;
    if (p.kind == 'lifetime') {
      lifetime = true;
    } else if (p.expiryMs == null || p.expiryMs! > nowMs) {
      // A subscription the store reports owned and current is
      // a live entitlement; its expiry, when the store reports
      // one, extends the premium horizon. KNOWN GAP (M6): the
      // on-device billing layer reports no expiry, so a
      // cancelled subscription stays live until a restore
      // query succeeds and finds it gone — a user who then
      // keeps billing unreachable keeps the Pass. Real expiry
      // needs server-side Play verification; do not invent a
      // local grace period here without a product decision.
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
  if (firstSeen != null && firstSeen > nowMs + kDayMs) {
    // A trial start more than a day in the future cannot be
    // legitimate (the high-water clock keeps effective now at
    // or past firstSeen) — fail closed instead of granting a
    // stretched trial.
    return const PremiumStatus(
      kind: PremiumKind.blocked,
      daysLeft: 0,
      premiumUntilMs: null,
      tamper: false,
    );
  }
  if (firstSeen == null) {
    return const PremiumStatus(
      kind: PremiumKind.trial,
      daysLeft: kTrialDays,
      premiumUntilMs: null,
      tamper: false,
    );
  }
  if (nowMs < firstSeen + kTrialDays * kDayMs) {
    // Clamp: a firstSeen stamp in the future (clock set ahead
    // at install, then corrected) must not report — or grant —
    // more than the trial length.
    final int rawDays =
        ((firstSeen + kTrialDays * kDayMs - nowMs) / kDayMs).ceil();
    return PremiumStatus(
      kind: PremiumKind.trial,
      daysLeft: rawDays > kTrialDays ? kTrialDays : rawDays,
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

  /// True when the last load() hit an unexpected error. Gates
  /// fail CLOSED while this is set (fixed 2026-12-18: before,
  /// a load that never completed left every gate open). A
  /// later load() retries and clears it.
  bool _loadFailed = false;
  String? _fingerprint;

  bool get loaded => _loaded;
  PremiumState get state => _state;

  /// Effective now: the wall clock, but never behind the
  /// stored high-water mark — rolling the phone clock back
  /// cannot stretch the trial or a grant.
  int get _nowMs {
    final int wall = DateTime.now().millisecondsSinceEpoch;
    final int highWater = _state.lastSeenMs ?? 0;
    return wall > highWater ? wall : highWater;
  }

  /// The high-water effective now, for the ad-unlock flow: grant
  /// times and the daily-cap day read the same clock the trial
  /// does, so rolling the phone clock back cannot stretch a
  /// 10-minute unlock, re-open yesterday's ad cap, or shorten
  /// the 1-hour gap between unlocks.
  int get effectiveNowMs => _nowMs;

  /// Today's rewarded-ad cap counter as stored.
  AdUnlockCapState get adUnlockCap => _state.adUnlockCap;

  /// Persists a consumed ad-unlock cap counter. Returns false —
  /// and the caller must grant NOTHING — when the state is not
  /// loaded, a tamper verdict stands, or the save fails. The cap
  /// is written before the session is treated as open, so a
  /// crash mid-grant can only lose an unlock, never duplicate
  /// one (fail closed).
  Future<bool> saveAdUnlockCap(AdUnlockCapState next) async {
    if (!_loaded || _loadFailed || _state.tamper) return false;
    if (next.corrupt) return false;
    final AdUnlockCapState previous = _state.adUnlockCap;
    _state.adUnlockCap = next;
    try {
      await _save();
    } catch (_) {
      _state.adUnlockCap = previous;
      return false;
    }
    notifyListeners();
    return true;
  }

  /// Advances and persists the high-water mark when the wall
  /// clock has moved past it.
  Future<void> _stampHighWater() async {
    final int wall = DateTime.now().millisecondsSinceEpoch;
    if ((_state.lastSeenMs ?? 0) < wall) {
      _state.lastSeenMs = wall;
      await _save();
    }
  }

  /// Loads the stored state (starting the device trial on
  /// first launch) — called from the project list and again
  /// from the editor, so the facts are re-read on more than
  /// one route into the app.
  Future<void> load() async {
    try {
      _fingerprint ??= await _channel.deviceFingerprint();
      final PremiumState stored = await _readStored();
      if (stored.fingerprint != null &&
          _fingerprint != null &&
          stored.fingerprint != _fingerprint) {
        // Records belong to a device fingerprint: a blob naming
        // a different device is not honoured here. Fail closed
        // (fixed 2026-12-18): this used to discard the blob and
        // start a FRESH trial, so an ANDROID_ID change reset
        // the clock. Now it is the safe tamper response —
        // premium locks, projects untouched, reinstall from
        // the store is the remedy. (On one physical device the
        // Keystore blob cannot move at all — decryption fails
        // first; this covers an ANDROID_ID change.)
        _state = PremiumState(fingerprint: _fingerprint, tamper: true);
      } else {
        _state = stored;
        _state.fingerprint ??= _fingerprint;
      }
      if (_state.tamper) {
        // Persist the tombstone over whatever was stored
        // (including a corrupt-blob marker), so the verdict
        // survives restarts.
        await _save();
      } else if (_state.adUnlockCap.corrupt) {
        // A corrupt ad-cap counter heals to "exhausted today":
        // ad unlocks refuse for the rest of today and work
        // tomorrow. Pass, trial and projects are untouched.
        _state.adUnlockCap = _state.adUnlockCap.healedFor(_nowMs);
        await _save();
        if (_state.firstSeenMs == null) {
          _state.firstSeenMs = _nowMs;
          await _save();
        }
      } else if (_state.firstSeenMs == null) {
        _state.firstSeenMs = _nowMs;
        await _save();
      }
      await _stampHighWater();
      _loadFailed = false;
    } catch (_) {
      // Unexpected load failure: fail closed, never open. The
      // block screen shows; a later load() retries.
      _loadFailed = true;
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
    final String? raw;
    try {
      raw = await _channel.loadBlob();
    } on LicenseCorruptException {
      // A blob exists but does not decrypt (tampered prefs, a
      // rotated Keystore key). Fail closed (fixed 2026-12-18):
      // this used to read as "no state", which silently
      // started a fresh 15-day trial — corrupting the license
      // store was a trial-reset button. Now it is the safe
      // tamper response: premium locks, projects untouched.
      return PremiumState(tamper: true);
    }
    // No blob at all: genuinely a first launch (or a platform
    // with no license store — web demo / iOS), trial may start.
    if (raw == null || raw.isEmpty) return PremiumState();
    try {
      final dynamic decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic> && decoded['v'] == 1) {
        return PremiumState.fromJson(decoded);
      }
    } on FormatException {
      // Falls through to the tamper verdict below.
    }
    // Stored bytes that are not a v1 state — corrupt, forged,
    // or from an unknown future format (downgrade). Same safe
    // response; never a fresh trial.
    return PremiumState(tamper: true);
  }

  Future<void> _save() async {
    _state.fingerprint ??= _fingerprint;
    await _channel.saveBlob(jsonEncode(_state.toJson()));
  }

  // --- Derivation routes (different call sites use different
  // routes, per the shield design — no single switch). ---

  /// Route A+B over the in-memory facts: card/store
  /// entitlement, then the trial window. Used by the Premium
  /// screen, the app-bar chip and the audio panels. A failed
  /// load reads as blocked — never as trial or premium.
  PremiumStatus statusNow() {
    if (_loadFailed) {
      return const PremiumStatus(
        kind: PremiumKind.blocked,
        daysLeft: 0,
        premiumUntilMs: null,
        tamper: false,
      );
    }
    return derivePremiumStatus(_state, _nowMs);
  }

  /// Route B only: is a Pass entitlement (card grant or store
  /// purchase) live right now, ignoring the trial? Used where
  /// the question is specifically "does this user hold a
  /// Pass" (e.g. the Vydra AI Pass quota tier). False until
  /// the state has loaded — gates fail closed, not open
  /// (fixed 2026-12-18).
  bool passEntitlementLive() {
    if (!_loaded || _loadFailed) return false;
    final PremiumStatus s = derivePremiumStatus(_state, _nowMs);
    return s.isPremium;
  }

  /// Route A only: the trial window, re-derived from the
  /// stored first-seen stamp. Used by the door's plan gate.
  /// False until loaded, on load failure, on tamper, and when
  /// no trial start is recorded (fixed 2026-12-18: a missing
  /// stamp used to mean "trial open").
  bool trialWindowOpen() {
    if (!_loaded || _loadFailed || _state.tamper) return false;
    final int? firstSeen = _state.firstSeenMs;
    if (firstSeen == null) return false;
    if (firstSeen > _nowMs + kDayMs) return false;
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
    if (stored.fingerprint != null &&
        _fingerprint != null &&
        stored.fingerprint != _fingerprint) {
      // Same fail-closed verdict as load(): a blob naming a
      // different device is a tamper tombstone, not a fresh
      // trial and not silently ignored.
      _state = PremiumState(fingerprint: _fingerprint, tamper: true);
    } else if (stored.firstSeenMs == null &&
        !stored.tamper &&
        _state.firstSeenMs != null) {
      // The store reads empty (blob deleted, or a platform
      // with no store) but this session already holds facts:
      // keep them. A vanished blob must not reset the trial
      // clock mid-session.
    } else {
      _state = stored;
      _state.fingerprint ??= _fingerprint;
    }
    _state.lastNativeCheckMs = _nowMs;
    await _save();
    await _stampHighWater();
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
  /// input. Records that fail validation (unknown product,
  /// empty token, impossible stamps) are dropped here as well
  /// as ignored at derivation, and nothing records over a
  /// tamper tombstone — reinstalling from the store is the
  /// remedy there, not a purchase event (fixed 2026-12-18).
  Future<void> recordStorePurchases(List<StorePurchaseRecord> purchases) async {
    if (_state.tamper) return;
    _state.storePurchases = <StorePurchaseRecord>[
      for (final StorePurchaseRecord p in purchases)
        if (isValidStorePurchase(p, _nowMs)) p,
    ];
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
    // Only the three Pass products grant anything; a purchase
    // event for any other product is not an entitlement.
    if (!isPassProductId(data.productId)) return;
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
  /// through the same entitlement path. The caller must have
  /// verified the code online — this only sanity-checks the
  /// grant shape and refuses to write over a tamper tombstone
  /// (fixed 2026-12-18).
  Future<void> recordCardGrant(int premiumUntilMs, String last4) async {
    if (_state.tamper) return;
    if (premiumUntilMs <= _nowMs) return;
    if (!RegExp(r'^[0-9]{4}$').hasMatch(last4)) return;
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
