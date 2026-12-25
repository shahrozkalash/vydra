/// Rewarded-ad delivery (AdMob), behind the same conditional-
/// import shim pattern as io_shim.dart / web_media.dart: the real
/// google_mobile_ads implementation compiles only where dart:io
/// exists (Android/iOS), and the stub serves web/desktop, where
/// the answer is an honest "no ad available" — never a fake
/// reward. Rewarded only: no banner, no interstitial, anywhere
/// in Vydra (decided 2026-12-25).
///
/// The single entry point is [showRewardedAd]; its outcome type
/// lives in ad_unlock.dart (RewardedAdOutcome).
library;

export 'rewarded_ads_stub.dart' if (dart.library.io) 'rewarded_ads_mobile.dart';
