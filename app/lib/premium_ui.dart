import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'theme.dart';

/// Vydra premium-feel components (2026-12-21) — own widgets,
/// no new tools. They use the existing [VydraMotion] tokens
/// (previously defined but referenced nowhere) and the existing
/// blue->teal identity, reserved for selected/Export states.
/// Local only until Sheroz approves wiring/push.

/// Press feedback for every tile/card: 0.97 scale + light haptic.
/// Replaces bare GestureDetectors (no ripple/cursor/feedback).
class VydraPressable extends StatefulWidget {
  const VydraPressable({
    super.key,
    required this.child,
    required this.onTap,
    this.semanticLabel,
  });

  final Widget child;
  final VoidCallback? onTap;
  final String? semanticLabel;

  @override
  State<VydraPressable> createState() => _VydraPressableState();
}

class _VydraPressableState extends State<VydraPressable> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: widget.semanticLabel,
      child: MouseRegion(
        cursor: widget.onTap == null
            ? SystemMouseCursors.basic
            : SystemMouseCursors.click,
        child: GestureDetector(
          onTapDown: widget.onTap == null
              ? null
              : (_) => setState(() => _down = true),
          onTapCancel: () => setState(() => _down = false),
          onTapUp: (_) => setState(() => _down = false),
          onTap: widget.onTap == null
              ? null
              : () {
                  HapticFeedback.selectionClick();
                  widget.onTap!();
                },
          child: AnimatedScale(
            scale: _down ? 0.97 : 1.0,
            duration: VydraMotion.fast,
            curve: VydraMotion.spring,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// Family-row swap (Trim/Effects/Text/...): 200ms crossfade with
/// a small rise. The preview above never moves — only the tool
/// row animates, per Sheroz's portrait rules.
class VydraFamilySwap extends StatelessWidget {
  const VydraFamilySwap({super.key, required this.familyKey, required this.child});

  /// Change this when the family changes to trigger the swap.
  final String familyKey;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: VydraMotion.fast,
      switchInCurve: VydraMotion.spring,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (Widget child, Animation<double> animation) {
        return FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, 0.08),
              end: Offset.zero,
            ).animate(animation),
            child: child,
          ),
        );
      },
      child: KeyedSubtree(key: ValueKey<String>(familyKey), child: child),
    );
  }
}

/// Selected pill that animates its fill instead of snapping:
/// neutral panel when idle, blue->teal selection tint when active.
class VydraSelectedPill extends StatelessWidget {
  const VydraSelectedPill({
    super.key,
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return VydraPressable(
      onTap: onTap,
      semanticLabel: label,
      child: AnimatedContainer(
        duration: VydraMotion.fast,
        curve: VydraMotion.spring,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          gradient: selected ? VydraColors.selectionGradientStrong : null,
          color: selected ? null : VydraColors.surface,
          borderRadius: BorderRadius.circular(VydraRadii.chip),
          border: Border.all(
            color: selected ? VydraColors.borderTeal : VydraColors.border,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 17, color: VydraColors.inkWhite),
            const SizedBox(width: 7),
            Text(
              label,
              style: const TextStyle(
                color: VydraColors.textPrimary,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Skeleton rows for loading lists — calmer than a spinner,
/// sized like the content that will replace them.
class VydraSkeleton extends StatefulWidget {
  const VydraSkeleton({super.key, this.rows = 3, this.rowHeight = 56});

  final int rows;
  final double rowHeight;

  @override
  State<VydraSkeleton> createState() => _VydraSkeletonState();
}

class _VydraSkeletonState extends State<VydraSkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1300),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (BuildContext context, Widget? child) {
        final double t = Curves.easeInOut.transform(_controller.value);
        return Column(
          children: List<Widget>.generate(widget.rows, (int i) {
            return Container(
              height: widget.rowHeight,
              margin: EdgeInsets.only(bottom: i == widget.rows - 1 ? 0 : 10),
              decoration: BoxDecoration(
                color: Color.lerp(
                  VydraColors.surface,
                  VydraColors.surfaceRaised,
                  t,
                ),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: VydraColors.hairline),
              ),
            );
          }),
        );
      },
    );
  }
}

/// Honest empty state: icon, plain title, one next action.
/// No fake tiles, no decoration pretending to be content.
class VydraEmptyState extends StatelessWidget {
  const VydraEmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.hint,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String hint;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                gradient: VydraColors.selectionGradient,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: VydraColors.borderTeal),
              ),
              child: Icon(icon, size: 30, color: VydraColors.inkWhite),
            ),
            const SizedBox(height: 16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: VydraColors.textPrimary,
                fontSize: 17,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.2,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              hint,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: VydraColors.textSecondary,
                fontSize: 13.5,
                height: 1.45,
              ),
            ),
            if (actionLabel != null && onAction != null) ...<Widget>[
              const SizedBox(height: 18),
              VydraPressable(
                onTap: onAction,
                semanticLabel: actionLabel,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
                  decoration: BoxDecoration(
                    gradient: VydraColors.primaryGradient,
                    borderRadius: BorderRadius.circular(VydraRadii.chip),
                  ),
                  child: Text(
                    actionLabel!,
                    style: const TextStyle(
                      color: VydraColors.onAccent,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
