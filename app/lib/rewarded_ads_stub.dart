/// Web/desktop rewarded-ad stub: AdMob has no web SDK and the
/// browser demo must never fake a reward, so every attempt is an
/// honest [RewardedAdOutcome.unavailable]. The UI turns that into
/// plain words ("No ad available right now — Vydra Pass unlocks
/// everything") and grants nothing.
library;

import 'ad_unlock.dart';

Future<RewardedAdOutcome> showRewardedAd() async =>
    RewardedAdOutcome.unavailable;
