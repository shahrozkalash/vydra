// Rewarded-ad session unlock tests (2026-12-25, tightened rules:
// 1 ad = one paid on-device tool, one project, max 10 minutes,
// timer runs idle, max 3/day, 1-hour gap, leave/switch/close
// ends it, expiry blocks new applies, corrupt state fails
// closed). Pure logic only — no ad SDK, no Flutter bindings.
// Run: flutter test test/ad_unlock_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:vydra/ad_unlock.dart';

const int minuteMs = 60 * 1000;
const int hourMs = 60 * minuteMs;

/// 10:00 local on a fixed day, so cap/cooldown arithmetic stays
/// inside one calendar day unless a test crosses midnight on
/// purpose.
final int t0 = DateTime(2026, 12, 25, 10).millisecondsSinceEpoch;

void main() {
  group('grant binds one tool on one project', () {
    test('granted tool unlocks; other tools and projects stay locked', () {
      final AdUnlockSessions s = AdUnlockSessions();
      final AdUnlockCapState? cap = s.grant(
        'beat_pump',
        'project-1',
        t0,
        const AdUnlockCapState(),
      );
      expect(cap, isNotNull);
      expect(s.isUnlocked('beat_pump', 'project-1', t0), isTrue);
      expect(s.isUnlocked('dj_blend', 'project-1', t0), isFalse);
      expect(s.isUnlocked('volume_envelope', 'project-1', t0), isFalse);
      expect(s.isUnlocked('beat_pump', 'project-2', t0), isFalse);
    });

    test('server/unknown tools and empty project grant nothing', () {
      final AdUnlockSessions s = AdUnlockSessions();
      expect(
        s.refusalFor('vydra_ai', 'project-1', t0, const AdUnlockCapState()),
        AdUnlockRefusal.unknownTool,
      );
      expect(
        s.refusalFor(
          'ai_edit_session',
          'project-1',
          t0,
          const AdUnlockCapState(),
        ),
        AdUnlockRefusal.unknownTool,
      );
      expect(s.grant('beat_pump', '', t0, const AdUnlockCapState()), isNull);
      expect(s.current, isNull);
    });

    test('re-granting the live session is refused, cap untouched', () {
      final AdUnlockSessions s = AdUnlockSessions();
      final AdUnlockCapState cap = s.grant(
        'beat_pump',
        'p1',
        t0,
        const AdUnlockCapState(),
      )!;
      expect(
        s.refusalFor('beat_pump', 'p1', t0 + minuteMs, cap),
        AdUnlockRefusal.alreadyUnlocked,
      );
      expect(cap.count, 1);
    });
  });

  group('10-minute timer runs even idle', () {
    test('unlocked inside 10 minutes, locked at expiry, no extension', () {
      final AdUnlockSessions s = AdUnlockSessions();
      s.grant('dj_blend', 'p1', t0, const AdUnlockCapState());
      // Repeated checks (keeping the tool open, idle or busy)
      // never move the expiry.
      for (int m = 1; m < 10; m++) {
        expect(s.isUnlocked('dj_blend', 'p1', t0 + m * minuteMs), isTrue);
      }
      expect(s.isUnlocked('dj_blend', 'p1', t0 + 10 * minuteMs - 1), isTrue);
      expect(s.isUnlocked('dj_blend', 'p1', t0 + 10 * minuteMs), isFalse);
      expect(s.isUnlocked('dj_blend', 'p1', t0 + 60 * minuteMs), isFalse);
    });

    test('minutes left counts down from 10', () {
      final AdUnlockSessions s = AdUnlockSessions();
      s.grant('beat_pump', 'p1', t0, const AdUnlockCapState());
      expect(s.current!.minutesLeftAt(t0), 10);
      expect(s.current!.minutesLeftAt(t0 + 3 * minuteMs), 7);
      expect(s.current!.minutesLeftAt(t0 + 10 * minuteMs), 0);
    });

    test('leaving the tool ends the session inside its 10 minutes', () {
      final AdUnlockSessions s = AdUnlockSessions();
      s.grant('beat_pump', 'p1', t0, const AdUnlockCapState());
      s.endSession(toolId: 'beat_pump', projectId: 'p1');
      expect(s.isUnlocked('beat_pump', 'p1', t0 + minuteMs), isFalse);
    });

    test('closing the project ends the session', () {
      final AdUnlockSessions s = AdUnlockSessions();
      s.grant('beat_pump', 'p1', t0, const AdUnlockCapState());
      s.endSession(projectId: 'p1');
      expect(s.current, isNull);
    });

    test('switching tool ends the old session', () {
      final AdUnlockSessions s = AdUnlockSessions();
      AdUnlockCapState cap = s.grant(
        'beat_pump',
        'p1',
        t0,
        const AdUnlockCapState(),
      )!;
      // User leaves Beat Pump (panel hook) and, after the gap,
      // unlocks DJ Blend instead: Beat Pump must not come back.
      s.endSession(toolId: 'beat_pump', projectId: 'p1');
      cap = s.grant('dj_blend', 'p1', t0 + hourMs, cap)!;
      expect(s.isUnlocked('dj_blend', 'p1', t0 + hourMs), isTrue);
      expect(s.isUnlocked('beat_pump', 'p1', t0 + hourMs), isFalse);
    });

    test('a fresh grant replaces any previous session outright', () {
      final AdUnlockSessions s = AdUnlockSessions();
      final AdUnlockCapState cap = s.grant(
        'beat_pump',
        'p1',
        t0,
        const AdUnlockCapState(),
      )!;
      s.grant('volume_envelope', 'p1', t0 + hourMs, cap);
      expect(s.isUnlocked('beat_pump', 'p1', t0 + hourMs), isFalse);
      expect(s.isUnlocked('volume_envelope', 'p1', t0 + hourMs), isTrue);
    });
  });

  group('daily cap 3 with 1-hour gap', () {
    test('second unlock inside the hour is refused as cooldown', () {
      final AdUnlockSessions s = AdUnlockSessions();
      final AdUnlockCapState cap = s.grant(
        'beat_pump',
        'p1',
        t0,
        const AdUnlockCapState(),
      )!;
      s.endSession();
      expect(
        s.refusalFor('dj_blend', 'p1', t0 + 30 * minuteMs, cap),
        AdUnlockRefusal.cooldown,
      );
      expect(s.grant('dj_blend', 'p1', t0 + 59 * minuteMs, cap), isNull);
      expect(s.refusalFor('dj_blend', 'p1', t0 + hourMs, cap), isNull);
    });

    test('three unlocks a day, the fourth is refused', () {
      final AdUnlockSessions s = AdUnlockSessions();
      AdUnlockCapState cap = const AdUnlockCapState();
      for (int i = 0; i < 3; i++) {
        final AdUnlockCapState? next = s.grant(
          'beat_pump',
          'p1',
          t0 + i * hourMs,
          cap,
        );
        expect(next, isNotNull);
        cap = next!;
        s.endSession();
      }
      expect(cap.count, 3);
      expect(
        s.refusalFor('beat_pump', 'p1', t0 + 3 * hourMs, cap),
        AdUnlockRefusal.dailyCapReached,
      );
      expect(s.grant('beat_pump', 'p1', t0 + 3 * hourMs, cap), isNull);
    });

    test('cap resets next day; cooldown still crosses midnight', () {
      final int late = DateTime(2026, 12, 25, 23, 30).millisecondsSinceEpoch;
      final AdUnlockSessions s = AdUnlockSessions();
      final AdUnlockCapState cap = AdUnlockCapState(
        dayKey: adUnlockDayKey(late),
        count: 3,
        lastGrantMs: late,
      );
      final int afterMidnight = late + 45 * minuteMs; // 00:15 next day
      expect(cap.remainingOn(afterMidnight), kAdUnlockDailyCap);
      expect(
        s.refusalFor('beat_pump', 'p1', afterMidnight, cap),
        AdUnlockRefusal.cooldown,
      );
      expect(s.refusalFor('beat_pump', 'p1', late + hourMs, cap), isNull);
    });

    test('a future last-grant stamp keeps the cooldown (fail closed)', () {
      const AdUnlockCapState cap = AdUnlockCapState(
        dayKey: '2026-12-25',
        count: 1,
        lastGrantMs: 9999999999999,
      );
      expect(cap.cooldownRemainingMs(t0), kAdUnlockCooldownMs);
      expect(cap.consumedOn(t0), isNull);
    });
  });

  group('cap state persistence shape', () {
    test('round-trips through JSON', () {
      final AdUnlockCapState cap = const AdUnlockCapState().consumedOn(t0)!;
      final AdUnlockCapState back = AdUnlockCapState.fromJson(cap.toJson());
      expect(back.corrupt, isFalse);
      expect(back.count, 1);
      expect(back.dayKey, adUnlockDayKey(t0));
      expect(back.lastGrantMs, t0);
    });

    test('missing value (old license blob) is a fresh counter', () {
      final AdUnlockCapState cap = AdUnlockCapState.fromJson(null);
      expect(cap.corrupt, isFalse);
      expect(cap.remainingOn(t0), kAdUnlockDailyCap);
    });

    test('corrupt shapes grant nothing and heal to exhausted-today', () {
      final List<dynamic> bad = <dynamic>[
        'not-a-map',
        <String, dynamic>{'dayKey': '25-12-2026', 'count': 0},
        <String, dynamic>{'dayKey': '2026-12-25', 'count': 99},
        <String, dynamic>{'dayKey': '2026-12-25', 'count': -1},
        <String, dynamic>{'dayKey': null, 'count': 2},
        <String, dynamic>{
          'dayKey': '2026-12-25',
          'count': 1,
          'lastGrantMs': null,
        },
        <String, dynamic>{
          'dayKey': '2026-12-25',
          'count': 0,
          'lastGrantMs': -5,
        },
      ];
      for (final dynamic raw in bad) {
        final AdUnlockCapState cap = AdUnlockCapState.fromJson(raw);
        expect(cap.corrupt, isTrue);
        expect(cap.remainingOn(t0), 0);
        expect(cap.consumedOn(t0), isNull);
        final AdUnlockSessions s = AdUnlockSessions();
        expect(
          s.refusalFor('beat_pump', 'p1', t0, cap),
          AdUnlockRefusal.corruptState,
        );
        final AdUnlockCapState healed = cap.healedFor(t0);
        expect(healed.corrupt, isFalse);
        expect(healed.remainingOn(t0), 0);
        expect(healed.remainingOn(t0 + 24 * hourMs), kAdUnlockDailyCap);
      }
    });
  });
}
