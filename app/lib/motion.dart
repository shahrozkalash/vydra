/// Vydra premium motion layer (Sheroz, 2026-12-24, from the
/// Motion Ui Interface reel https://facebook.com/reel/1146520814389665/).
///
/// One shared home for the reel's six micro-interactions, with
/// the reel's numbers kept exact:
///
/// 01 Button press    — sinks to 95%, then springs back
/// 02 Pull to refresh — finger moves 100%, the list only 35%
/// 03 Rolling number  — digits roll into place, 100 ms apart
/// 04 Drag to reorder — lifts to 105%, the others slide away
/// 05 Card expand     — ease-out, fast first then slow, 350 ms
/// 06 Success tick    — circle first, then the tick, 470 ms
///
/// Rules honoured here: every animation is interruptible and
/// never blocks input (press feedback rides a [Listener], so
/// the child's own tap/gesture handling is untouched), nothing
/// scales the preview or any slider/timeline surface, and the
/// platform reduced-motion setting ([MediaQueryData.disableAnimations])
/// turns every effect into an instant state change. All of it
/// is transform/opacity/paint only — no layout thrash — so it
/// stays light on a low-end phone (Oppo F17 class).
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

/// The reel's numbers, in one place. Tests pin these values so
/// a later tweak cannot silently drift away from the reel.
abstract final class VydraMotion {
  /// 01 — press sink.
  static const double pressScale = 0.95;

  /// 01 — how fast the sink lands (the spring back is physics,
  /// see [pressSpring]).
  static const Duration pressInDuration = Duration(milliseconds: 90);

  /// 01 — the spring back: under-damped, so it overshoots a
  /// hair past 1.0 and settles, like the reel.
  static const SpringDescription pressSpring = SpringDescription(
    mass: 1,
    stiffness: 380,
    damping: 22,
  );

  /// 02 — the list follows only this fraction of the finger.
  static const double pullResistance = 0.35;

  /// 03 — stagger between neighbouring digits rolling in.
  static const Duration digitStagger = Duration(milliseconds: 100);

  /// 03 — one digit's roll.
  static const Duration digitRollDuration = Duration(milliseconds: 240);

  /// 04 — drag lift.
  static const double dragLiftScale = 1.05;

  /// 05 — card expand, ease-out (fast first, then slow).
  static const Duration expandDuration = Duration(milliseconds: 350);
  static const Curve expandCurve = Curves.easeOut;

  /// 06 — circle-then-tick, total.
  static const Duration successDuration = Duration(milliseconds: 470);

  /// 06 — the circle owns the first 55% of [successDuration];
  /// the tick draws in the remainder.
  static const double successCircleShare = 0.55;

  /// True when the platform asks for reduced motion; every
  /// widget in this file then jumps straight to its end state.
  static bool reducedMotion(BuildContext context) =>
      MediaQuery.maybeOf(context)?.disableAnimations ?? false;

  /// 02 — pure form of the pull resistance, for tests: at the
  /// top edge a downward finger drag moves the list 35% as far;
  /// anywhere else the offset passes through untouched.
  static double pullOffset(double fingerOffset, {required bool atTop}) =>
      (atTop && fingerOffset > 0)
          ? fingerOffset * pullResistance
          : fingerOffset;

  /// 06 — circle draw progress (0..1) at overall progress [t].
  static double successCircleProgress(double t) =>
      (t / successCircleShare).clamp(0.0, 1.0).toDouble();

  /// 06 — tick draw progress (0..1) at overall progress [t];
  /// stays 0 until the circle is done.
  static double successTickProgress(double t) =>
      ((t - successCircleShare) / (1 - successCircleShare))
          .clamp(0.0, 1.0)
          .toDouble();
}

/// 01 — press feedback: sinks to [VydraMotion.pressScale] while
/// a pointer is held, then springs back on release. Built on a
/// [Listener] so it never competes with the child's own tap
/// handling — buttons, InkWells and gestures inside keep
/// working, and a second press mid-spring simply retargets the
/// same controller (interruptible, never blocking).
///
/// Wrap buttons and tiles only. Never wrap sliders, the
/// timeline, or the preview: scale there would hurt precision
/// (and the preview must never shrink).
class VydraPressable extends StatefulWidget {
  const VydraPressable({
    super.key,
    required this.child,
    this.enabled = true,
    this.scale = VydraMotion.pressScale,
  });

  final Widget child;
  final bool enabled;
  final double scale;

  @override
  State<VydraPressable> createState() => _VydraPressableState();
}

class _VydraPressableState extends State<VydraPressable>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    value: 1,
    lowerBound: 0.8,
    upperBound: 1.1,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _down() {
    if (!widget.enabled || VydraMotion.reducedMotion(context)) return;
    _controller.animateTo(
      widget.scale,
      duration: VydraMotion.pressInDuration,
      curve: Curves.easeOut,
    );
  }

  void _up() {
    if (VydraMotion.reducedMotion(context)) {
      _controller.value = 1;
      return;
    }
    _controller.animateWith(
      SpringSimulation(
        VydraMotion.pressSpring,
        _controller.value,
        1,
        0,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => _down(),
      onPointerUp: (_) => _up(),
      onPointerCancel: (_) => _up(),
      child: AnimatedBuilder(
        animation: _controller,
        builder: (BuildContext context, Widget? child) => Transform.scale(
          scale: _controller.value,
          child: child,
        ),
        child: widget.child,
      ),
    );
  }
}

/// 02 — scroll physics carrying the reel's pull resistance:
/// at the top edge the list follows only
/// [VydraMotion.pullResistance] (35%) of the finger; normal
/// scrolling and the bottom bounce are stock
/// [BouncingScrollPhysics].
class VydraPullPhysics extends BouncingScrollPhysics {
  const VydraPullPhysics({super.parent});

  @override
  VydraPullPhysics applyTo(ScrollPhysics? ancestor) =>
      VydraPullPhysics(parent: buildParent(ancestor));

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) {
    // offset > 0 with the list pinned at its top edge is the
    // pull-down gesture; that is the one the reel resists.
    if (offset > 0 && position.pixels <= position.minScrollExtent) {
      return VydraMotion.pullOffset(offset, atTop: true);
    }
    return super.applyPhysicsToUserOffset(position, offset);
  }
}

/// 02 — pull-to-refresh with the 35% resistance baked in.
/// The wrapped scrollable must use [VydraPullRefresh.physics]
/// (always-scrollable, so the pull works even when the list
/// is shorter than the screen). [onRefresh] must do real work
/// (reload the projects from the store) — never a fake spin.
class VydraPullRefresh extends StatelessWidget {
  const VydraPullRefresh({
    super.key,
    required this.onRefresh,
    required this.child,
    this.color = Colors.white,
  });

  final Future<void> Function() onRefresh;
  final Widget child;
  final Color color;

  /// The physics the wrapped list must carry.
  static const ScrollPhysics physics = VydraPullPhysics(
    parent: AlwaysScrollableScrollPhysics(),
  );

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: onRefresh,
      // Armed after ~56dp of list travel; at 35% resistance
      // that is a ~160dp finger pull — deliberate, not twitchy.
      displacement: 56,
      color: color,
      backgroundColor: const Color(0xFF1A1A1A),
      child: child,
    );
  }
}

/// 03 — a number whose digits roll into place, staggered
/// [VydraMotion.digitStagger] (100 ms) apart, left to right.
/// For discrete readouts (export %, project counts). Do NOT
/// use on continuously scrubbed slider values — rolling there
/// would lag behind the finger and jitter.
class VydraRollingNumber extends StatefulWidget {
  const VydraRollingNumber({
    super.key,
    required this.value,
    this.suffix = '',
    this.style,
  });

  final int value;
  final String suffix;
  final TextStyle? style;

  @override
  State<VydraRollingNumber> createState() => _VydraRollingNumberState();
}

class _VydraRollingNumberState extends State<VydraRollingNumber> {
  int _direction = 1;

  @override
  void didUpdateWidget(VydraRollingNumber oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != oldWidget.value) {
      _direction = widget.value > oldWidget.value ? 1 : -1;
    }
  }

  @override
  Widget build(BuildContext context) {
    final String digits = widget.value.abs().toString();
    final TextStyle style = (widget.style ?? const TextStyle()).copyWith(
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
    );
    return Semantics(
      label: '${widget.value}${widget.suffix}',
      child: ExcludeSemantics(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (widget.value < 0) Text('-', style: style),
            for (int i = 0; i < digits.length; i++)
              _RollingDigit(
                // Keyed from the right so 9% -> 10% keeps the
                // units column's identity instead of reshuffling.
                key: ValueKey<int>(digits.length - 1 - i),
                digit: digits[i],
                delay: VydraMotion.digitStagger * i,
                direction: _direction,
                style: style,
              ),
            if (widget.suffix.isNotEmpty) Text(widget.suffix, style: style),
          ],
        ),
      ),
    );
  }
}

class _RollingDigit extends StatefulWidget {
  const _RollingDigit({
    super.key,
    required this.digit,
    required this.delay,
    required this.direction,
    required this.style,
  });

  final String digit;
  final Duration delay;
  final int direction;
  final TextStyle style;

  @override
  State<_RollingDigit> createState() => _RollingDigitState();
}

class _RollingDigitState extends State<_RollingDigit> {
  late String _shown = widget.digit;
  Timer? _timer;

  @override
  void didUpdateWidget(_RollingDigit oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.digit == _shown) return;
    _timer?.cancel();
    if (widget.delay == Duration.zero ||
        VydraMotion.reducedMotion(context)) {
      _shown = widget.digit;
    } else {
      _timer = Timer(widget.delay, () {
        if (mounted) setState(() => _shown = widget.digit);
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool reduced = VydraMotion.reducedMotion(context);
    return ClipRect(
      child: AnimatedSwitcher(
        duration: reduced ? Duration.zero : VydraMotion.digitRollDuration,
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (Widget child, Animation<double> animation) {
          final bool incoming =
              (child.key as ValueKey<String>).value == _shown;
          final double from = incoming ? widget.direction.toDouble() : 0;
          final double to = incoming ? 0 : -widget.direction.toDouble();
          return FadeTransition(
            opacity: animation,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: Offset(0, from),
                end: Offset(0, to),
              ).animate(animation),
              child: child,
            ),
          );
        },
        layoutBuilder:
            (Widget? currentChild, List<Widget> previousChildren) =>
                Stack(
          alignment: Alignment.center,
          children: <Widget>[
            ...previousChildren,
            if (currentChild != null) currentChild,
          ],
        ),
        child: Text(_shown, key: ValueKey<String>(_shown), style: widget.style),
      ),
    );
  }
}

/// 04 — the lifted drag proxy for a [ReorderableListView]:
/// scales to [VydraMotion.dragLiftScale] (105%) as the drag
/// picks up, with a soft shadow; the list's own reorder
/// animation slides the other rows out of the way. Pass as
/// `proxyDecorator: vydraDragLiftProxy`.
Widget vydraDragLiftProxy(
  Widget child,
  int index,
  Animation<double> animation,
) {
  return AnimatedBuilder(
    animation: animation,
    builder: (BuildContext context, Widget? inner) {
      final double t = Curves.easeOut.transform(
        animation.value.clamp(0.0, 1.0).toDouble(),
      );
      final bool reduced = VydraMotion.reducedMotion(context);
      return Transform.scale(
        scale: reduced ? 1 : 1 + (VydraMotion.dragLiftScale - 1) * t,
        child: Material(
          color: Colors.transparent,
          elevation: reduced ? 0 : 8 * t,
          shadowColor: Colors.black54,
          child: inner,
        ),
      );
    },
    child: child,
  );
}

/// 05 — card expand/collapse: [VydraMotion.expandDuration]
/// (350 ms) ease-out — fast first, then slow — growing from
/// the top edge so the card's header stays put. Interruptible:
/// flipping [expanded] mid-flight retargets from the current
/// height. The child stays built while collapsed (cheap for
/// the small confirmation blocks this wraps); guard any
/// force-unwraps inside it for the collapsed state.
class VydraExpand extends StatelessWidget {
  const VydraExpand({
    super.key,
    required this.expanded,
    required this.child,
  });

  final bool expanded;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedSize(
      duration: VydraMotion.reducedMotion(context)
          ? Duration.zero
          : VydraMotion.expandDuration,
      curve: VydraMotion.expandCurve,
      alignment: Alignment.topCenter,
      child: expanded
          ? child
          : const SizedBox(width: double.infinity, height: 0),
    );
  }
}

/// 06 — success tick: the circle draws first, then the tick
/// inside it, [VydraMotion.successDuration] (470 ms) total.
/// Plays once on mount; give it a [ValueKey] tied to the
/// result (e.g. the exported file's path) so a fresh success
/// replays it instead of showing the settled tick.
class VydraSuccessTick extends StatefulWidget {
  const VydraSuccessTick({
    super.key,
    this.size = 22,
    this.color = Colors.white,
    this.strokeWidth = 2,
  });

  final double size;
  final Color color;
  final double strokeWidth;

  @override
  State<VydraSuccessTick> createState() => _VydraSuccessTickState();
}

class _VydraSuccessTickState extends State<VydraSuccessTick>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: VydraMotion.successDuration,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (VydraMotion.reducedMotion(context)) {
      _controller.value = 1;
    } else if (!_controller.isAnimating && _controller.value == 0) {
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Done',
      child: AnimatedBuilder(
        animation: _controller,
        builder: (BuildContext context, Widget? _) => CustomPaint(
          size: Size.square(widget.size),
          painter: _SuccessTickPainter(
            progress: _controller.value,
            color: widget.color,
            strokeWidth: widget.strokeWidth,
          ),
        ),
      ),
    );
  }
}

class _SuccessTickPainter extends CustomPainter {
  const _SuccessTickPainter({
    required this.progress,
    required this.color,
    required this.strokeWidth,
  });

  final double progress;
  final Color color;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final Offset center = size.center(Offset.zero);
    final double radius = (math.min(size.width, size.height) - strokeWidth) / 2;

    // Circle first, starting at the top, clockwise.
    final double circle = VydraMotion.successCircleProgress(progress);
    if (circle > 0) {
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        -math.pi / 2,
        math.pi * 2 * circle,
        false,
        paint,
      );
    }

    // Then the tick: short stroke down-right, long stroke up-right.
    final double tick = VydraMotion.successTickProgress(progress);
    if (tick > 0) {
      final Offset a = center + Offset(-radius * 0.45, radius * 0.02);
      final Offset b = center + Offset(-radius * 0.12, radius * 0.38);
      final Offset c = center + Offset(radius * 0.5, -radius * 0.34);
      final Path path = Path()..moveTo(a.dx, a.dy);
      // First segment owns the first 40% of the tick's draw.
      if (tick <= 0.4) {
        final Offset p = Offset.lerp(a, b, tick / 0.4)!;
        path.lineTo(p.dx, p.dy);
      } else {
        path.lineTo(b.dx, b.dy);
        final Offset p = Offset.lerp(b, c, (tick - 0.4) / 0.6)!;
        path.lineTo(p.dx, p.dy);
      }
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(_SuccessTickPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.color != color ||
      oldDelegate.strokeWidth != strokeWidth;
}
