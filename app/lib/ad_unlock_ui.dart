/// Rewarded-ad unlock UI + session controller (2026-12-25).
///
/// The flow, exactly as decided: trial ended, no Pass, user taps
/// a locked paid on-device tool -> "Watch 1 ad — unlock <tool>
/// for 10 minutes" -> reward earned -> that one tool opens on
/// that project for max 10 minutes (timer runs idle too; max 3
/// unlocks a day, 1-hour gap between them). Trial, Pass and free-core users
/// never see any of this; server features (Vydra AI, AI Edit
/// Session, Match This Edit) are never offered an ad.
///
/// Design rules: portrait, near-black panels, white/grey text;
/// blue stays reserved for selected states and Export, so the
/// Watch button is flat white. No banner/interstitial anywhere.
library;

import 'package:flutter/material.dart';

import 'ad_unlock.dart';
import 'premium.dart';
import 'rewarded_ads.dart';
import 'theme.dart';

/// Owns the one live ad-unlock session (in-memory only: closing
/// the app ends it by construction) and the watch-an-ad flow.
/// The daily cap persists through PremiumController's encrypted
/// license blob.
class AdUnlockController extends ChangeNotifier {
  AdUnlockController._();

  static final AdUnlockController instance = AdUnlockController._();

  final AdUnlockSessions _sessions = AdUnlockSessions();
  bool _watching = false;

  bool get watching => _watching;

  /// Whether [toolName] is open on [projectId] through an ad
  /// session right now. A tamper verdict kills any session on
  /// sight — ad unlocks never soften the shield.
  bool isUnlocked(String toolName, String projectId) {
    final PremiumController pc = PremiumController.instance;
    if (!pc.loaded || pc.statusNow().tamper) {
      _sessions.endSession();
      return false;
    }
    final AdUnlockTool? tool = adUnlockToolByName(toolName);
    if (tool == null) return false;
    return _sessions.isUnlocked(tool.id, projectId, pc.effectiveNowMs);
  }

  /// Plain-words session state for a tool panel header, or null
  /// when no session covers it ("Beat Pump unlocked · 7 minutes
  /// left").
  String? sessionLine(String toolName, String projectId) {
    if (!isUnlocked(toolName, projectId)) return null;
    final AdUnlockSession? s = _sessions.current;
    if (s == null) return null;
    final int now = PremiumController.instance.effectiveNowMs;
    final int mins = s.minutesLeftAt(now);
    return '$toolName unlocked · $mins ${mins == 1 ? 'minute' : 'minutes'} left';
  }

  /// The user left the tool (panel closed/switched) or closed
  /// the project: the session ends, even inside its 10 minutes.
  void endSession({String? toolName, String? projectId}) {
    final AdUnlockTool? tool = toolName == null
        ? null
        : adUnlockToolByName(toolName);
    if (toolName != null && tool == null) return;
    if (_sessions.current == null) return;
    _sessions.endSession(toolId: tool?.id, projectId: projectId);
    notifyListeners();
  }

  /// Export finished: drops an expired session. Export itself
  /// is never gated by a session.
  void onExportFinished() {
    if (_sessions.current == null) return;
    _sessions.endIfExpired(PremiumController.instance.effectiveNowMs);
    notifyListeners();
  }

  /// Ad unlocks still available today (for plain-words copy).
  int get unlocksLeftToday {
    final PremiumController pc = PremiumController.instance;
    if (!pc.loaded) return 0;
    return pc.adUnlockCap.remainingOn(pc.effectiveNowMs);
  }

  /// Whether the ad option may be offered at all right now:
  /// loaded, trial ended, no Pass, no tamper verdict. Trial and
  /// Pass users never see ads.
  bool get offerable {
    final PremiumController pc = PremiumController.instance;
    if (!pc.loaded) return false;
    final PremiumStatus s = pc.statusNow();
    return s.isBlocked && !s.tamper;
  }

  /// Shows the unlock dialog for [toolName] on [projectId] and,
  /// if the user chooses it, runs the rewarded ad and grants the
  /// session. [onGetPass] routes to the Premium screen (passed
  /// in so this file never imports the screen that hosts its
  /// info card). Refusals are explained BEFORE any ad is shown,
  /// so nobody watches an ad that cannot unlock anything.
  Future<void> offerUnlock(
    BuildContext context, {
    required String toolName,
    required String projectId,
    required VoidCallback onGetPass,
  }) async {
    final AdUnlockTool? tool = adUnlockToolByName(toolName);
    if (tool == null || !offerable || _watching) return;
    final PremiumController pc = PremiumController.instance;
    final AdUnlockRefusal? refusal = _sessions.refusalFor(
      tool.id,
      projectId,
      pc.effectiveNowMs,
      pc.adUnlockCap,
    );
    if (refusal == AdUnlockRefusal.alreadyUnlocked) return;
    if (refusal != null) {
      _snack(context, _refusalCopy(refusal, tool.name));
      return;
    }
    final bool? watch = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        backgroundColor: VydraColors.surface,
        title: Text(
          'Watch 1 ad — unlock ${tool.name} for 10 minutes',
          style: const TextStyle(
            color: VydraColors.textPrimary,
            fontSize: 17,
            fontWeight: FontWeight.w700,
          ),
        ),
        content: Text(
          'Watch 1 ad to use ${tool.name} on this project for '
          '10 minutes. The timer runs even if you keep the '
          'tool open, and it locks earlier if you leave or '
          'switch tool or close the project. When time runs '
          'out, a running operation finishes and export stays '
          'open — no new apply until the next unlock.\n\n'
          '${unlocksLeftToday} of $kAdUnlockDailyCap ad unlocks '
          'left today, with a 1-hour gap between unlocks. '
          'Vydra Pass unlocks everything, unlimited, no ads.'
          '${AdMobConfig.usingTestIds ? '\n\nDevelopment build: this is a Google test ad.' : ''}',
          style: const TextStyle(
            color: VydraColors.textSecondary,
            fontSize: 13,
            height: 1.4,
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Not now'),
          ),
          TextButton(
            onPressed: () {
              Navigator.of(dialogContext).pop(false);
              onGetPass();
            },
            child: const Text('Get Pass'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: VydraColors.inkWhite,
              foregroundColor: VydraColors.background,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Watch 1 ad'),
          ),
        ],
      ),
    );
    if (watch != true || !context.mounted) return;
    await _watchAndGrant(context, tool: tool, projectId: projectId);
  }

  Future<void> _watchAndGrant(
    BuildContext context, {
    required AdUnlockTool tool,
    required String projectId,
  }) async {
    if (_watching) return;
    _watching = true;
    notifyListeners();
    try {
      final RewardedAdOutcome outcome = await showRewardedAd();
      if (!context.mounted) return;
      switch (outcome) {
        case RewardedAdOutcome.unavailable:
          _snack(
            context,
            'No ad available right now — Vydra Pass unlocks '
            'everything. Nothing was changed.',
          );
          return;
        case RewardedAdOutcome.dismissedWithoutReward:
          _snack(
            context,
            'Ad closed before it finished — ${tool.name} stays '
            'locked. Nothing was changed.',
          );
          return;
        case RewardedAdOutcome.earned:
          break;
      }
      // Reward earned: grant, persisting the consumed daily cap
      // BEFORE the tool is treated as open. Any failure here
      // ends the just-granted session — fail closed, never a
      // free unlock.
      final PremiumController pc = PremiumController.instance;
      if (!offerable) return;
      final AdUnlockCapState? nextCap = _sessions.grant(
        tool.id,
        projectId,
        pc.effectiveNowMs,
        pc.adUnlockCap,
      );
      if (nextCap == null) {
        final AdUnlockRefusal refusal =
            _sessions.refusalFor(
              tool.id,
              projectId,
              pc.effectiveNowMs,
              pc.adUnlockCap,
            ) ??
            AdUnlockRefusal.dailyCapReached;
        _snack(context, _refusalCopy(refusal, tool.name));
        return;
      }
      final bool saved = await pc.saveAdUnlockCap(nextCap);
      if (!saved) {
        _sessions.endSession(toolId: tool.id, projectId: projectId);
        if (context.mounted) {
          _snack(
            context,
            'The unlock could not be saved, so ${tool.name} '
            'stays locked. Your project is untouched.',
          );
        }
        return;
      }
      notifyListeners();
      if (context.mounted) {
        _snack(
          context,
          '${tool.name} unlocked for 10 minutes on this project.',
        );
      }
    } finally {
      _watching = false;
      notifyListeners();
    }
  }

  /// Whole minutes until the 1-hour gap passes (0 = ready).
  int get cooldownMinutesLeft {
    final PremiumController pc = PremiumController.instance;
    if (!pc.loaded) return 0;
    final int ms = pc.adUnlockCap.cooldownRemainingMs(pc.effectiveNowMs);
    return ms <= 0 ? 0 : (ms / 60000).ceil();
  }

  String _refusalCopy(AdUnlockRefusal refusal, String toolName) {
    switch (refusal) {
      case AdUnlockRefusal.dailyCapReached:
        return 'Today\u2019s $kAdUnlockDailyCap ad unlocks are '
            'used up — $toolName unlocks again tomorrow, or '
            'any time with Vydra Pass.';
      case AdUnlockRefusal.cooldown:
        final int mins = cooldownMinutesLeft;
        return 'Ad unlocks are 1 hour apart — $toolName can be '
            'unlocked again in $mins '
            '${mins == 1 ? 'minute' : 'minutes'}, or any time '
            'with Vydra Pass. Export stays open either way.';
      case AdUnlockRefusal.corruptState:
        return 'Ad unlocks are unavailable today — Vydra Pass '
            'unlocks everything. Your project is untouched.';
      case AdUnlockRefusal.unknownTool:
        return '$toolName is a Vydra Pass feature.';
      case AdUnlockRefusal.alreadyUnlocked:
        return '$toolName is already unlocked on this project.';
    }
  }

  void _snack(BuildContext context, String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }
}

/// The Premium-screen explainer, shown only when the trial has
/// ended without a Pass. It carries no Watch button on purpose:
/// an unlock is bound to one tool on one project, so the actual
/// offer lives on the locked tool inside the editor. This card
/// just states the option honestly.
class AdUnlockInfoCard extends StatelessWidget {
  const AdUnlockInfoCard({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AdUnlockController.instance,
      builder: (BuildContext context, Widget? _) {
        if (!AdUnlockController.instance.offerable) {
          return const SizedBox.shrink();
        }
        final int left = AdUnlockController.instance.unlocksLeftToday;
        return Container(
          padding: const EdgeInsets.all(16),
          decoration: vydraCardDecoration(radius: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const Text(
                'Or unlock one tool with an ad',
                style: TextStyle(
                  color: VydraColors.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'In the editor, tap a locked paid tool and watch '
                '1 ad to unlock it for 10 minutes on that '
                'project — up to $kAdUnlockDailyCap ad unlocks a '
                'day ($left left today), 1 hour apart. The free '
                'manual core stays open either way; Vydra AI '
                'stays Pass-only.',
                style: const TextStyle(
                  color: VydraColors.textSecondary,
                  fontSize: 12,
                  height: 1.4,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
