/// The Vydra Pass screens (M5): the Premium screen and the
/// block screen shown when the trial has ended (or a tamper
/// verdict has landed). Both host the same live body — status,
/// what Pass unlocks, plan options, access-card redeem — so a
/// blocked user reaches purchase and redeem in place.
///
/// Design language matches the app: glossy black, chrome
/// silver, floating glass cards. Everything stated here is
/// honest about the current build: Pass is sold through
/// Google Play billing once Vydra is on the Play Store; on a
/// sideloaded build the purchase buttons say exactly that.
/// Card codes are promo / gift / support codes — they are
/// checked online when the checker launches with the store
/// release, and nothing here fake-accepts a code.
library;

import 'package:flutter/material.dart';
import 'package:mobile_video_pro/mobile_video_pro.dart';

import 'premium.dart';
import 'theme.dart';

/// Opens the Premium screen. Every Pass entry point in the
/// app (app-bar chip, Export & License banner, paywall routes
/// from gated features) comes through here.
Future<void> openPremiumScreen(BuildContext context) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (BuildContext context) => const PremiumScreen(),
    ),
  );
}

/// What Pass unlocks — only the features that are truly gated
/// in this build (badged Pass since M3/M4 and gated in M5).
const List<String> kPassUnlocks = <String>[
  'AI Edit Session — your own AI drives the edit',
  'Match This Edit — copy a reference video\u2019s editing',
  'Volume Envelope — keyframed clip volume',
  'Beat Pump — volume that breathes with the beat',
  'DJ Blend — beat-matched song handovers',
];

class PremiumScreen extends StatelessWidget {
  const PremiumScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Vydra Pass',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[Color(0xFF0A0A0A), VydraColors.background],
          ),
        ),
        child: const PremiumBody(),
      ),
    );
  }
}

/// The shared Premium body: live status header, unlock list,
/// plan options, restore, and the access-card redeem card.
class PremiumBody extends StatefulWidget {
  const PremiumBody({super.key});

  @override
  State<PremiumBody> createState() => _PremiumBodyState();
}

class _PremiumBodyState extends State<PremiumBody> {
  final TextEditingController _codeController = TextEditingController();
  String? _redeemNote;
  bool _redeemNoteIsError = false;

  @override
  void dispose() {
    _codeController.dispose();
    super.dispose();
  }

  void _snack(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  /// The store note every unavailable-billing path lands on:
  /// plain words, no cryptic error, nothing pretended.
  static const String _storeNote =
      'Pass purchases open when Vydra reaches the Play Store. '
      'Your trial and projects are unaffected.';

  Future<void> _buyTapped(PassPlanOption plan) async {
    // The real Play Billing flow (M5-3): if the store can
    // sell, the Play sheet opens and the entitlement arrives
    // through the controller's purchase listener, from
    // store-signed data. If it cannot (this build did not
    // come from the Play Store — there is no listing yet),
    // the plain store note is the whole answer.
    final BillingAvailability availability =
        await PassBilling.instance.status();
    if (!mounted) return;
    if (!availability.available) {
      _snack(_storeNote);
      return;
    }
    final String? error = await PassBilling.instance.buy(
      plan.productId,
      isSub: plan.isSubscription,
    );
    if (!mounted) return;
    if (error != null) _snack(error);
  }

  Future<void> _restoreTapped() async {
    final List<BillingPurchaseData>? restored =
        await PassBilling.instance.restore();
    if (!mounted) return;
    if (restored == null) {
      _snack(_storeNote);
      return;
    }
    await PremiumController.instance.refreshFromStore();
    if (!mounted) return;
    _snack(
      restored.isEmpty
          ? 'No Pass purchase found on this Play account.'
          : 'Your Pass is restored.',
    );
  }

  void _redeemTapped() {
    final String input = _codeController.text;
    final String? error = cardCodeFormatError(input);
    if (error != null) {
      setState(() {
        _redeemNote = error;
        _redeemNoteIsError = true;
      });
      return;
    }
    // The code is well-formed — and that is all this build can
    // honestly say. Codes are checked online (whether the code
    // exists, is revoked, or is live on another phone); the
    // checker launches with the Play Store release. No
    // entitlement is granted here.
    setState(() {
      _redeemNote = 'That code is well-formed. Card codes are '
          'checked online, and the checker launches with '
          'Vydra\u2019s Play Store release — keep your code safe '
          'until then. Nothing was changed.';
      _redeemNoteIsError = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: PremiumController.instance,
      builder: (BuildContext context, Widget? _) {
        final PremiumStatus status = PremiumController.instance.statusNow();
        // The sections, composed per orientation at the
        // end of this builder: portrait stacks them in one
        // scrolling column, exactly as before; LANDSCAPE
        // panes them — status and unlocks on the left,
        // plans, restore and redeem on the right (whole-app
        // pro language, Sheroz 2026-12-07).
        final List<Widget> leftSections = <Widget>[
          _PassHeader(status: status),
          const SizedBox(height: 16),
            _glassCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const Text(
                    'What Pass unlocks',
                    style: TextStyle(
                      color: VydraColors.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 10),
                  // Unlocks as a two-column checklist. Width
                  // at 360dp: card inner 360-32-32=296; two
                  // columns + 10dp gap = 143dp each, text
                  // wraps inside its column.
                  LayoutBuilder(
                    builder:
                        (BuildContext context, BoxConstraints c) {
                      final double colW = (c.maxWidth - 10) / 2;
                      return Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: <Widget>[
                          for (final String item in kPassUnlocks)
                            SizedBox(
                              width: colW,
                              child: Row(
                                crossAxisAlignment:
                                    CrossAxisAlignment.start,
                                children: <Widget>[
                                  const Icon(
                                    Icons.check_circle_outline,
                                    size: 15,
                                    color: VydraColors.selection,
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      item,
                                      style: const TextStyle(
                                        color:
                                            VydraColors.textSecondary,
                                        fontSize: 12,
                                        height: 1.3,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'Manual editing is the free core during your '
                    'trial — every tool above is open right now '
                    'while the trial runs.',
                    style: TextStyle(
                      color: VydraColors.textTertiary,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
        ];
        final List<Widget> rightSections = <Widget>[
          const Padding(
            padding: EdgeInsets.only(bottom: 10),
            child: Text(
              'Plans',
              style: TextStyle(
                color: VydraColors.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          for (final PassPlanOption plan in kPassPlans) ...<Widget>[
              _glassCard(
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: VydraColors.selectionSoft,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              plan.period.toUpperCase(),
                              style: const TextStyle(
                                color: VydraColors.selection,
                                fontSize: 9.5,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.6,
                              ),
                            ),
                          ),
                          const SizedBox(height: 5),
                          Text(
                            plan.name,
                            style: const TextStyle(
                              color: VydraColors.textPrimary,
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            plan.blurb,
                            style: const TextStyle(
                              color: VydraColors.textSecondary,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    _GoldPillButton(
                      label: 'Get Pass',
                      onPressed: status.isPremium
                          ? null
                          : () => _buyTapped(plan),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
            ],
            TextButton(
              onPressed: _restoreTapped,
              child: const Text('Restore purchases'),
            ),
            const SizedBox(height: 8),
            _glassCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const Text(
                    'Have an access card?',
                    style: TextStyle(
                      color: VydraColors.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Promo, gift and support codes grant Pass '
                    'time. Enter the 12-digit code from your card.',
                    style: TextStyle(
                      color: VydraColors.textSecondary,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: TextField(
                          controller: _codeController,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            hintText: '1234 5678 9012',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      _GoldPillButton(
                        label: 'Redeem',
                        onPressed: _redeemTapped,
                      ),
                    ],
                  ),
                  if (_redeemNote != null) ...<Widget>[
                    const SizedBox(height: 10),
                    Text(
                      _redeemNote!,
                      style: TextStyle(
                        color: _redeemNoteIsError
                            ? VydraColors.error
                            : VydraColors.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 16),
          const Text(
            'Pass is sold through Google Play billing in the '
            'store build — the store collects payment and '
            'shows the price in your currency on its own '
            'sheet. The trial is tied to this device and '
            'needs no payment card.',
            style: TextStyle(
              color: VydraColors.textTertiary,
              fontSize: 11,
            ),
          ),
        ];
        if (MediaQuery.orientationOf(context) ==
            Orientation.landscape) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 16, 8, 32),
                  children: leftSections,
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(8, 16, 16, 32),
                  children: rightSections,
                ),
              ),
            ],
          );
        }
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          children: <Widget>[
            ...leftSections,
            const SizedBox(height: 16),
            ...rightSections,
          ],
        );
      },
    );
  }
}

class _PassHeader extends StatelessWidget {
  const _PassHeader({required this.status});

  final PremiumStatus status;

  @override
  Widget build(BuildContext context) {
    final String detail;
    if (status.tamper) {
      detail = 'This copy of Vydra is modified.';
    } else if (status.isPremium) {
      detail = status.daysLeft == null
          ? 'Every Pass feature is unlocked on this device.'
          : 'Unlocked for ${status.daysLeft} more '
              '${status.daysLeft == 1 ? 'day' : 'days'} on this device.';
    } else if (status.isTrial) {
      detail = 'Everything is unlocked while your trial runs — '
          'including every Pass feature below.';
    } else {
      detail = 'Your free trial has ended on this device.';
    }
    return _glassCard(
      child: Row(
        children: <Widget>[
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: VydraColors.selectionSoft,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: VydraColors.selection.withValues(alpha: 0.55),
              ),
            ),
            child: const Icon(
              Icons.workspace_premium,
              size: 28,
              color: VydraColors.selection,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  status.statusLine,
                  style: const TextStyle(
                    color: VydraColors.textPrimary,
                    fontSize: 19,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  detail,
                  style: const TextStyle(
                    color: VydraColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The Pass screen's primary action (Studio Phase 3): the
/// champagne-gold gradient as a pill — the same recipe as the
/// editor's SilverFilledButton (polished metal fill, black
/// label, dimmed while disabled) at the compact scale the
/// plan and redeem rows wear. Decoration only; the handlers
/// it carries are the call sites' own.
class _GoldPillButton extends StatelessWidget {
  const _GoldPillButton({required this.label, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    const BorderRadius pillRadius = BorderRadius.all(Radius.circular(999));
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: VydraColors.silverGradient,
        borderRadius: pillRadius,
      ),
      child: Opacity(
        opacity: onPressed == null ? 0.45 : 1,
        child: FilledButton(
          onPressed: onPressed,
          style: FilledButton.styleFrom(
            backgroundColor: Colors.transparent,
            foregroundColor: VydraColors.onAccent,
            shadowColor: Colors.transparent,
            shape: const RoundedRectangleBorder(borderRadius: pillRadius),
            textStyle: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
          ),
          child: Text(label),
        ),
      ),
    );
  }
}

Widget _glassCard({required Widget child}) {
  // +91: flat Nexora panel (name kept for call sites).
  return Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: VydraColors.surface,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: VydraColors.border),
    ),
    child: child,
  );
}

/// The full-screen block shown when the trial has ended
/// without a Pass (the plan doc: after the 15 days the user
/// pays, or the app is blocked on that device) — and, in its
/// tamper variant, when a confirmed tamper verdict has
/// landed. Either way the user's projects, videos and photos
/// are never touched; purchase and redeem are the way back
/// in, hosted in place by the same Premium body.
class BlockedScreen extends StatelessWidget {
  const BlockedScreen({super.key, required this.tamper});

  final bool tamper;

  @override
  Widget build(BuildContext context) {
    if (tamper) {
      return Scaffold(
        body: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: <Color>[Color(0xFF0A0A0A), VydraColors.background],
            ),
          ),
          child: const SafeArea(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Icon(
                    Icons.shield_outlined,
                    size: 48,
                    color: VydraColors.silver,
                  ),
                  SizedBox(height: 16),
                  Text(
                    'This copy of Vydra is modified',
                    style: TextStyle(
                      color: VydraColors.textPrimary,
                      fontSize: 21,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  SizedBox(height: 8),
                  Text(
                    'Premium is locked on this copy. Reinstall '
                    'Vydra from the store to continue. Your '
                    'projects, videos and photos are untouched — '
                    'only the app\u2019s own license data was '
                    'cleared.',
                    style: TextStyle(
                      color: VydraColors.textSecondary,
                      fontSize: 14,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[Color(0xFF0A0A0A), VydraColors.background],
          ),
        ),
        child: const SafeArea(
          child: Column(
            children: <Widget>[
              Padding(
                padding: EdgeInsets.fromLTRB(24, 32, 24, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      'Your trial has ended',
                      style: TextStyle(
                        color: VydraColors.textPrimary,
                        fontSize: 23,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    SizedBox(height: 8),
                    Text(
                      'Vydra is blocked on this device until Pass '
                      'is unlocked. Your projects are exactly '
                      'where you left them — unlocking brings '
                      'everything back.',
                      style: TextStyle(
                        color: VydraColors.textSecondary,
                        fontSize: 14,
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(height: 8),
              Expanded(child: PremiumBody()),
            ],
          ),
        ),
      ),
    );
  }
}
