# Vydra rewarded-ad unlock — DECIDED 25 Dec 2026 (Sheroz: "Ok do it in right way")

Status: built local (tests 16/16), pushed to main 25 Dec 2026 at Sheroz's word
("Just push it") as bac104b with Google TEST ad IDs — earns nothing until real IDs
land at M6. CI was RED on bac104b (pre-existing VydraMotion duplicate import +
bad const in main.dart since 24 Dec; google_mobile_ads 5.3.1 vs compileSdk/AGP).
Fix pushed 25 Dec night: theme import hides VydraMotion, const removed,
google_mobile_ads ^9.3.0 + Dart/Flutter floors raised, compileSdk 36 explicit.
CI green + Sheroz Oppo test are the gates.

Sheroz proposed: user watches 2 ads to unlock a paid tool for 1 minute.
Spark verdict: idea is good, parameters are not. Use Google **AdMob rewarded ads**
(AdSense is for websites; AdMob is the in-app product). Rewarded ads are shown only
after the user explicitly chooses to view one, in exchange for an in-app reward.
Sheroz approved the right-way model below, then caught the loophole himself
("why should they buy the Pass, they do all work without closing that session") —
so the session is deliberately tight, a taste/emergency unlock, not a free Pass:
**1 ad = one paid on-device tool, one project, maximum 10 minutes.**

## Session defined (tightened 25 Dec, Sheroz's catch)
Example: trial ended, user taps Finder (locked) → "Watch 1 ad" → Finder opens for
10 minutes on that project. The timer runs even if they keep the tool open idle —
keeping the session open never extends it. Session ends earlier on leaving the
tool, switching tool, closing the project, or closing the app. At expiry only an
operation already running finishes; no new apply can start; export stays allowed
(the project is never held hostage). **Max 3 ad-unlocks per day, 1-hour gap between
unlocks.** Only that one tool unlocks; other paid tools stay locked.
UI copy: "Watch 1 ad — unlock <tool> for 10 minutes".
Pass remains clearly worth buying: all paid tools, unlimited time, no ads, no
waiting, plus Vydra AI. Ad users get one tool, 10 minutes, 3 times a day.

## Why not 2 ads / 1 minute
- Two rewarded ads can take ~60s to watch; 1 minute of tool time expires mid-edit.
- Pakistan/South-Asia rewarded eCPM is roughly $1–3 per 1,000 views, so 2 ads earn
  roughly $0.002–0.006 (under ~Rs 2). That cannot fund server-cost AI (Vydra AI quota).
- On-device brains cost ~nothing per use, so they are the right ad-unlock tools.

## Decided model
- Free manual core: unchanged, no ads forced.
- 15-day trial and Vydra Pass: unchanged, no ads.
- After trial, instead of a hard block: **1 rewarded ad unlocks one on-device paid
  tool on one project for max 10 minutes** (timer runs idle too; expiry lets a
  running operation finish + export allowed, no new apply; never locks the project).
- Vydra AI (server) and other server-cost features: Pass only — ad revenue alone
  does not cover server cost.
- Max 3 ad-unlocks/day + 1-hour gap between unlocks, so Pass keeps clear value
  (all tools, unlimited, no ads/waiting, generous Vydra AI quota).
- If no ad is available/offline: show Pass option plainly, never fake an unlock.

## Launch requirements (M6, with store launch)
- AdMob account owner must be 18+ (parent/guardian or brother's account, matching the
  planned brother-owned Play Store account); payments issued in that person's name.
- Payment threshold $100; identity + address (PIN by post) verification before payout.
- Play listing must declare ads; privacy policy, consent flow (UMP), Data Safety form.
- Test ad units only in development; never tap own live ads (invalid-traffic ban risk).
- Server-side reward verification (SSV) so patched apps cannot fake rewards; reward
  grant must fail closed like the entitlement stub.
- No banner/interstitial ads in the editor (premium feel); rewarded only, user-chosen.
