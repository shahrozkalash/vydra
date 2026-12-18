// Fail-closed entitlement tests (red-team round 2026-12-18).
// Run: flutter test test/premium_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:vydra/premium.dart';

const int now = 1800000000000; // fixed "now" for derivation

StorePurchaseRecord rec({
  String productId = PassProducts.monthly,
  String kind = 'sub',
  String token = 'tok-123',
  int purchasedMs = now - kDayMs,
  int? expiryMs,
  bool active = true,
  int verifiedMs = now - 1000,
}) {
  return StorePurchaseRecord(
    productId: productId,
    kind: kind,
    orderId: 'order-1',
    purchaseToken: token,
    purchasedMs: purchasedMs,
    expiryMs: expiryMs,
    active: active,
    verifiedMs: verifiedMs,
  );
}

PremiumState stateWith(List<StorePurchaseRecord> purchases) {
  return PremiumState(
    firstSeenMs: now - 30 * kDayMs, // trial long over
    storePurchases: purchases,
  );
}

void main() {
  group('store purchase validation fails closed', () {
    test('a valid subscription record is premium', () {
      final PremiumStatus s =
          derivePremiumStatus(stateWith(<StorePurchaseRecord>[rec()]), now);
      expect(s.kind, PremiumKind.premium);
    });

    test('unknown product id grants nothing', () {
      final PremiumStatus s = derivePremiumStatus(
        stateWith(<StorePurchaseRecord>[rec(productId: 'some_other_product')]),
        now,
      );
      expect(s.kind, PremiumKind.blocked);
    });

    test('empty purchase token grants nothing', () {
      final PremiumStatus s = derivePremiumStatus(
        stateWith(<StorePurchaseRecord>[rec(token: '  ')]),
        now,
      );
      expect(s.kind, PremiumKind.blocked);
    });

    test('lifetime kind on a subscription product grants nothing', () {
      final PremiumStatus s = derivePremiumStatus(
        stateWith(<StorePurchaseRecord>[rec(kind: 'lifetime')]),
        now,
      );
      expect(s.kind, PremiumKind.blocked);
    });

    test('zero purchase/verification stamps grant nothing', () {
      final PremiumStatus s = derivePremiumStatus(
        stateWith(<StorePurchaseRecord>[
          rec(purchasedMs: 0, verifiedMs: 0),
        ]),
        now,
      );
      expect(s.kind, PremiumKind.blocked);
    });

    test('future-dated purchase grants nothing', () {
      final PremiumStatus s = derivePremiumStatus(
        stateWith(<StorePurchaseRecord>[
          rec(purchasedMs: now + 30 * kDayMs),
        ]),
        now,
      );
      expect(s.kind, PremiumKind.blocked);
    });

    test('a real lifetime record is premium', () {
      final PremiumStatus s = derivePremiumStatus(
        stateWith(<StorePurchaseRecord>[
          rec(productId: PassProducts.lifetime, kind: 'lifetime'),
        ]),
        now,
      );
      expect(s.kind, PremiumKind.premium);
      expect(s.daysLeft, isNull);
    });

    test('expired subscription is blocked', () {
      final PremiumStatus s = derivePremiumStatus(
        stateWith(<StorePurchaseRecord>[
          rec(expiryMs: now - 1000),
        ]),
        now,
      );
      expect(s.kind, PremiumKind.blocked);
    });
  });

  group('trial clock cannot be stretched', () {
    test('firstSeen far in the future is blocked, not a long trial', () {
      final PremiumState s = PremiumState(firstSeenMs: now + 365 * kDayMs);
      expect(derivePremiumStatus(s, now).kind, PremiumKind.blocked);
    });

    test('daysLeft never exceeds the trial length', () {
      final PremiumState s = PremiumState(firstSeenMs: now + 3600000);
      final PremiumStatus st = derivePremiumStatus(s, now);
      expect(st.kind, PremiumKind.trial);
      expect(st.daysLeft, lessThanOrEqualTo(kTrialDays));
    });

    test('tamper state is blocked even with a live purchase', () {
      final PremiumState s = stateWith(<StorePurchaseRecord>[rec()])
        ..tamper = true;
      final PremiumStatus st = derivePremiumStatus(s, now);
      expect(st.kind, PremiumKind.blocked);
      expect(st.tamper, isTrue);
    });
  });
}
