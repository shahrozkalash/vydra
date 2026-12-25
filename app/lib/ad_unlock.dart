/// Rewarded-ad session unlock (decided 2026-12-25, Sheroz:
/// "Ok do it in right way", then tightened the same day when he
/// caught the loophole — "why should they buy the Pass, they do
/// all work without closing that session").
///
/// Model: after the 15-day trial ends without a Vydra Pass, the
/// free manual core stays open and the paid on-device tools stay
/// locked. Watching ONE AdMob rewarded ad unlocks ONE paid
/// on-device tool, on ONE project, for a maximum of 10 minutes.
/// The timer runs even idle — keeping the tool open never
/// extends it. The unlock ends earlier when the user leaves the
/// tool, switches tool, closes the project, or closes the app.
/// At expiry only an operation already running finishes; no new
/// apply can start; export stays allowed (the project is never
/// held hostage). Max 3 ad unlocks per day, with a 1-hour gap
/// between unlocks. A taste/emergency unlock, not a free Pass:
/// Pass is all tools, unlimited, no ads, no waiting, plus
/// Vydra AI.
///
/// Free-core, trial and Pass users never see ads. Vydra AI and
/// the other server-cost features are never ad-unlockable (ad
/// revenue does not cover server cost) — they stay Pass-only.
///
/// This file is PURE Dart (no Flutter, no plugin imports) so the
/// session/cap/cooldown rules are unit-testable on their own and
/// fail closed like the entitlement core in premium.dart:
/// unknown tools, corrupt cap state, exhausted caps and active
/// cooldowns grant nothing. The live session itself is in-memory
/// only — closing the app ends it by construction. Only the
/// daily-cap/cooldown counter persists, inside the same
/// Keystore-encrypted license blob as the entitlement state
/// (see PremiumState.adUnlockCap).

/// How long one rewarded ad unlocks one tool: 10 minutes max
/// (Sheroz, 2026-12-25), timer running even idle, ending earlier
/// on leave/switch/close. At expiry a running operation finishes
/// and export stays allowed, but no new apply can start.
const int kAdUnlockSessionMinutes = 10;
const int kAdUnlockSessionMs = kAdUnlockSessionMinutes * 60 * 1000;

/// Ad unlocks per day, across all tools.
const int kAdUnlockDailyCap = 3;

/// Minimum gap between two ad unlocks: 1 hour from the previous
/// grant, across tools, projects and app restarts (the last
/// grant time persists with the cap counter).
const int kAdUnlockCooldownMs = 60 * 60 * 1000;

/// AdMob identifiers — the single constants place, like
/// PassProducts in premium.dart.
///
/// THESE ARE GOOGLE'S PUBLIC TEST IDs. They serve test ads only
/// and earn nothing. Real IDs come at M6 from the brother-owned
/// AdMob account (18+, same owner as the Play Store account):
/// replace the App ID here AND in AndroidManifest.xml
/// (com.google.android.gms.ads.APPLICATION_ID), and the rewarded
/// ad-unit ID here. Never tap live ads on a development build —
/// invalid-traffic bans are how AdMob accounts die.
class AdMobConfig {
  /// Google's test App ID for Android (contains '~').
  static const String androidAppId = 'ca-app-pub-3940256099942544~3347511713';

  /// Google's test rewarded ad-unit ID for Android (contains '/').
  static const String androidRewardedAdUnitId =
      'ca-app-pub-3940256099942544/5224354917';

  /// True while the IDs above are Google's test IDs. The UI says
  /// so in plain words on development builds instead of
  /// pretending the ads are live.
  static const bool usingTestIds = true;
}

/// One paid on-device tool that a rewarded ad may unlock.
class AdUnlockTool {
  const AdUnlockTool({required this.id, required this.name});

  /// Stable internal id the session grant is bound to.
  final String id;

  /// User-facing name, exactly as the tool tile shows it.
  final String name;
}

/// The ad-unlockable tools: the paid ON-DEVICE tools that carry a
/// real gate in this build (the three Pass audio tools). AI Edit
/// Session, Match This Edit and Vydra AI are deliberately absent —
/// server/own-AI features are Pass-only. When an on-device brain
/// (Finder, Enhancer, …) gains its own individual gate, its id
/// joins this list and the same session rules apply; a tool with
/// no gate must never be listed here (no fake unlocks).
const List<AdUnlockTool> kAdUnlockTools = <AdUnlockTool>[
  AdUnlockTool(id: 'volume_envelope', name: 'Volume Envelope'),
  AdUnlockTool(id: 'beat_pump', name: 'Beat Pump'),
  AdUnlockTool(id: 'dj_blend', name: 'DJ Blend'),
];

AdUnlockTool? adUnlockToolById(String toolId) {
  for (final AdUnlockTool t in kAdUnlockTools) {
    if (t.id == toolId) return t;
  }
  return null;
}

AdUnlockTool? adUnlockToolByName(String name) {
  for (final AdUnlockTool t in kAdUnlockTools) {
    if (t.name == name) return t;
  }
  return null;
}

/// The local calendar day key ('2026-12-25') a timestamp falls
/// in — the daily cap resets on the user's local midnight. The
/// caller passes the entitlement core's high-water time, so
/// rolling the phone clock back cannot re-open yesterday's cap
/// or shorten the cooldown.
String adUnlockDayKey(int nowMs) {
  final DateTime d = DateTime.fromMillisecondsSinceEpoch(nowMs);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${d.year.toString().padLeft(4, '0')}-${two(d.month)}-${two(d.day)}';
}

final RegExp _dayKeyPattern = RegExp(r'^\d{4}-\d{2}-\d{2}$');

/// The persisted cap/cooldown counter: how many ad unlocks were
/// granted on [dayKey], and when the last one was granted.
/// Stored inside the license blob; the session itself never
/// persists.
class AdUnlockCapState {
  const AdUnlockCapState({
    this.dayKey,
    this.count = 0,
    this.lastGrantMs,
    this.corrupt = false,
  });

  /// Local day the count belongs to; null before the first grant.
  final String? dayKey;

  /// Grants already used on [dayKey] (0..kAdUnlockDailyCap).
  final int count;

  /// When the most recent grant happened (the cooldown clock).
  /// Survives the day rollover: a grant at 23:30 still blocks
  /// the next unlock until 00:30.
  final int? lastGrantMs;

  /// The stored bytes were not a valid cap state. Fail closed:
  /// no grants until the state heals (see [healedFor]).
  final bool corrupt;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'dayKey': dayKey,
    'count': count,
    'lastGrantMs': lastGrantMs,
  };

  /// Parses the stored counter. A missing value (a license blob
  /// from before ad unlocks existed) is a fresh counter, not
  /// corruption. Anything present but malformed — wrong types,
  /// a bad day key, a count outside 0..cap, a non-positive grant
  /// stamp, a count with no day — is corrupt and grants nothing;
  /// tampering with the counter must never manufacture unlocks.
  static AdUnlockCapState fromJson(dynamic raw) {
    if (raw == null) return const AdUnlockCapState();
    if (raw is! Map) return const AdUnlockCapState(corrupt: true);
    final dynamic day = raw['dayKey'];
    final dynamic n = raw['count'];
    final dynamic last = raw['lastGrantMs'];
    if (day != null && (day is! String || !_dayKeyPattern.hasMatch(day))) {
      return const AdUnlockCapState(corrupt: true);
    }
    if (n is! int || n < 0 || n > kAdUnlockDailyCap) {
      return const AdUnlockCapState(corrupt: true);
    }
    if (last != null && (last is! int || last <= 0)) {
      return const AdUnlockCapState(corrupt: true);
    }
    if (day == null && n != 0) {
      return const AdUnlockCapState(corrupt: true);
    }
    if (n > 0 && last == null) {
      return const AdUnlockCapState(corrupt: true);
    }
    return AdUnlockCapState(
      dayKey: day as String?,
      count: n,
      lastGrantMs: last as int?,
    );
  }

  /// Grants remaining on the day containing [nowMs] (cap only;
  /// the cooldown is separate). A counter from an earlier day
  /// reads as a fresh day; corrupt state reads as exhausted.
  int remainingOn(int nowMs) {
    if (corrupt) return 0;
    if (dayKey != adUnlockDayKey(nowMs)) return kAdUnlockDailyCap;
    final int left = kAdUnlockDailyCap - count;
    return left < 0 ? 0 : left;
  }

  /// Milliseconds until the next unlock may be granted, 0 when
  /// the 1-hour gap has passed. A last-grant stamp in the future
  /// (clock games the high-water mark did not already absorb)
  /// keeps the full cooldown — fail closed, never negative.
  int cooldownRemainingMs(int nowMs) {
    if (corrupt) return kAdUnlockCooldownMs;
    final int? last = lastGrantMs;
    if (last == null) return 0;
    final int readyMs = last + kAdUnlockCooldownMs;
    if (nowMs >= readyMs) return 0;
    final int left = readyMs - nowMs;
    return left > kAdUnlockCooldownMs ? kAdUnlockCooldownMs : left;
  }

  /// The counter after one more grant at [nowMs], or null when
  /// no grant may be made (cap reached, cooldown running, or
  /// corrupt). Pure: the caller persists the result BEFORE
  /// granting the session, so a failed save grants nothing.
  AdUnlockCapState? consumedOn(int nowMs) {
    if (remainingOn(nowMs) <= 0) return null;
    if (cooldownRemainingMs(nowMs) > 0) return null;
    final String today = adUnlockDayKey(nowMs);
    return AdUnlockCapState(
      dayKey: today,
      count: dayKey == today ? count + 1 : 1,
      lastGrantMs: nowMs,
    );
  }

  /// Self-healing for corrupt state: rewritten as "cap exhausted
  /// today, cooldown starting now", so ad unlocks refuse for the
  /// rest of today and work normally tomorrow. Only ad unlocks
  /// are affected — Pass and the free core never read this
  /// counter.
  AdUnlockCapState healedFor(int nowMs) {
    if (!corrupt) return this;
    return AdUnlockCapState(
      dayKey: adUnlockDayKey(nowMs),
      count: kAdUnlockDailyCap,
      lastGrantMs: nowMs,
    );
  }
}

/// How one rewarded-ad attempt ended (delivered by
/// rewarded_ads.dart; declared here so the pure logic and both
/// platform implementations share one type).
enum RewardedAdOutcome {
  /// The user watched the ad and earned the reward. This is the
  /// ONLY outcome that may grant an unlock.
  earned,

  /// The ad was shown but closed before the reward was earned.
  /// Nothing unlocks; the daily cap is not consumed.
  dismissedWithoutReward,

  /// No ad could be shown: offline, no fill, unsupported
  /// platform (web/desktop/iOS until it unparks), or the SDK
  /// failed. Nothing unlocks; the UI says so in plain words and
  /// offers Vydra Pass instead.
  unavailable,
}

/// Why a grant was refused. Plain-words UI copy maps from these.
enum AdUnlockRefusal {
  /// Not an ad-unlockable tool (server feature, free tool, or a
  /// tool with no gate in this build).
  unknownTool,

  /// That exact tool is already unlocked on that project — no
  /// second ad, no cap consumed.
  alreadyUnlocked,

  /// Today's cap (3) is used up.
  dailyCapReached,

  /// The 1-hour gap since the last unlock has not passed.
  cooldown,

  /// The stored cap counter is corrupt; refuse (fail closed).
  corruptState,
}

/// One live ad-unlock session: one tool, one project, granted at
/// a moment, expiring 10 minutes later whether used or idle.
class AdUnlockSession {
  const AdUnlockSession({
    required this.toolId,
    required this.projectId,
    required this.grantedMs,
  });

  final String toolId;
  final String projectId;
  final int grantedMs;

  int get expiresMs => grantedMs + kAdUnlockSessionMs;

  /// At/past the 10 minutes: no new apply may start. An operation
  /// already running finishes (the gate is only checked when an
  /// apply starts) and export stays allowed.
  bool isExpiredAt(int nowMs) => nowMs >= expiresMs;

  /// Whole minutes left, for plain-words UI ("7 minutes left");
  /// 0 once expired.
  int minutesLeftAt(int nowMs) {
    final int leftMs = expiresMs - nowMs;
    if (leftMs <= 0) return 0;
    return (leftMs / 60000).ceil();
  }
}

/// The in-memory session holder. One session at a time: granting
/// a different tool (switching tool) replaces — ends — the old
/// session. Nothing here persists: closing the app ends the
/// session by construction, and leaving/switching tool or
/// closing the project ends it through [endSession]. Keeping a
/// session open never extends it: expiry is grant time + 10
/// minutes, idle or not.
class AdUnlockSessions {
  AdUnlockSession? _session;

  AdUnlockSession? get current => _session;

  /// Whether [toolId] is unlocked on [projectId] right now: the
  /// live session names exactly that tool and project and its 10
  /// minutes have not run out. Other paid tools stay locked.
  bool isUnlocked(String toolId, String projectId, int nowMs) {
    final AdUnlockSession? s = _session;
    if (s == null) return false;
    if (s.toolId != toolId || s.projectId != projectId) return false;
    return !s.isExpiredAt(nowMs);
  }

  /// Why a grant for [toolId] on [projectId] would be refused
  /// right now, or null when it may proceed. Checked BEFORE an
  /// ad is shown, so a user never watches an ad that cannot
  /// unlock anything.
  AdUnlockRefusal? refusalFor(
    String toolId,
    String projectId,
    int nowMs,
    AdUnlockCapState cap,
  ) {
    if (adUnlockToolById(toolId) == null) {
      return AdUnlockRefusal.unknownTool;
    }
    if (projectId.isEmpty) return AdUnlockRefusal.unknownTool;
    if (isUnlocked(toolId, projectId, nowMs)) {
      return AdUnlockRefusal.alreadyUnlocked;
    }
    if (cap.corrupt) return AdUnlockRefusal.corruptState;
    if (cap.remainingOn(nowMs) <= 0) {
      return AdUnlockRefusal.dailyCapReached;
    }
    if (cap.cooldownRemainingMs(nowMs) > 0) {
      return AdUnlockRefusal.cooldown;
    }
    return null;
  }

  /// Grants the session after a reward was earned. Returns the
  /// cap counter to persist, or null when refused (in which case
  /// nothing changed). The caller persists the returned counter
  /// first and only then treats the tool as open; if persisting
  /// fails it must call [endSession] and refuse — fail closed.
  /// Granting a different tool ends the previous session
  /// (switching tool ends the session).
  AdUnlockCapState? grant(
    String toolId,
    String projectId,
    int nowMs,
    AdUnlockCapState cap,
  ) {
    if (refusalFor(toolId, projectId, nowMs, cap) != null) return null;
    final AdUnlockCapState? nextCap = cap.consumedOn(nowMs);
    if (nextCap == null) return null;
    _session = AdUnlockSession(
      toolId: toolId,
      projectId: projectId,
      grantedMs: nowMs,
    );
    return nextCap;
  }

  /// Ends the session: the user left the tool, switched tool,
  /// closed the project, or closed the app. With [toolId] /
  /// [projectId] given, only a matching session ends (there is
  /// only ever one session, so these are guards, not a
  /// collection).
  void endSession({String? toolId, String? projectId}) {
    final AdUnlockSession? s = _session;
    if (s == null) return;
    if (toolId != null && s.toolId != toolId) return;
    if (projectId != null && s.projectId != projectId) return;
    _session = null;
  }

  /// Cleanup hook (export finished, panel rebuilt): drops a
  /// session whose 10 minutes have run out so stale state never
  /// lingers. Export itself is never gated by a session.
  void endIfExpired(int nowMs) {
    final AdUnlockSession? s = _session;
    if (s != null && s.isExpiredAt(nowMs)) _session = null;
  }
}
