/// Android rewarded ads via google_mobile_ads (AdMob).
///
/// TEST IDs ONLY until M6 (see AdMobConfig in ad_unlock.dart):
/// Google's public test App ID is in AndroidManifest.xml and the
/// test rewarded ad-unit ID is in AdMobConfig. Real IDs arrive
/// with the brother-owned AdMob account at store launch; nothing
/// here invents or hardcodes a real ID.
///
/// Fail-closed rules:
/// - Only an earned reward reports [RewardedAdOutcome.earned];
///   dismissing early, no fill, offline and every SDK error
///   report unavailable/dismissed and grant nothing.
/// - iOS reports unavailable: iOS is parked, there is no
///   GADApplicationIdentifier in the iOS build, and initializing
///   the SDK without one would crash. When iOS unparks, its App
///   ID + ad unit join AdMobConfig and this guard lifts.
/// - Desktop (dart:io present, no plugin) likewise unavailable.
library;

import 'dart:async';
import 'dart:io' show Platform;

import 'package:google_mobile_ads/google_mobile_ads.dart';

import 'ad_unlock.dart';

bool _sdkInitialized = false;
bool _adInFlight = false;

/// Loads and shows one rewarded ad, resolving with how it ended.
/// One at a time: a second call while an ad is loading/showing
/// reports unavailable rather than stacking ads.
Future<RewardedAdOutcome> showRewardedAd() async {
  if (!Platform.isAndroid) return RewardedAdOutcome.unavailable;
  if (_adInFlight) return RewardedAdOutcome.unavailable;
  _adInFlight = true;
  try {
    if (!_sdkInitialized) {
      await MobileAds.instance.initialize();
      _sdkInitialized = true;
    }
    final Completer<RewardedAdOutcome> done = Completer<RewardedAdOutcome>();
    bool earned = false;
    await RewardedAd.load(
      adUnitId: AdMobConfig.androidRewardedAdUnitId,
      request: const AdRequest(),
      rewardedAdLoadCallback: RewardedAdLoadCallback(
        onAdLoaded: (RewardedAd ad) {
          ad.fullScreenContentCallback = FullScreenContentCallback(
            onAdDismissedFullScreenContent: (RewardedAd ad) {
              ad.dispose();
              if (!done.isCompleted) {
                done.complete(
                  earned
                      ? RewardedAdOutcome.earned
                      : RewardedAdOutcome.dismissedWithoutReward,
                );
              }
            },
            onAdFailedToShowFullScreenContent: (RewardedAd ad, AdError error) {
              ad.dispose();
              if (!done.isCompleted) {
                done.complete(RewardedAdOutcome.unavailable);
              }
            },
          );
          ad.show(
            onUserEarnedReward: (AdWithoutView ad, RewardItem reward) {
              earned = true;
            },
          );
        },
        onAdFailedToLoad: (LoadAdError error) {
          // No fill / offline / SDK refusal: plain unavailable,
          // never a retry loop and never a fake reward.
          if (!done.isCompleted) {
            done.complete(RewardedAdOutcome.unavailable);
          }
        },
      ),
    );
    // A load that neither fills nor fails must not hang the
    // unlock flow forever.
    return await done.future.timeout(
      const Duration(seconds: 30),
      onTimeout: () => RewardedAdOutcome.unavailable,
    );
  } catch (_) {
    return RewardedAdOutcome.unavailable;
  } finally {
    _adInFlight = false;
  }
}
