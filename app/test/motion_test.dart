// Premium-motion reel system tests (Sheroz, 2026-12-24).
// Run: flutter test test/motion_test.dart
//
// Pins the reel's exact numbers (Motion Ui Interface,
// https://facebook.com/reel/1146520814389665/) and the
// behaviour of each of the six motions, including the
// reduced-motion path.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vydra/motion.dart';

Widget _host(Widget child, {bool reducedMotion = false}) {
  return MaterialApp(
    home: MediaQuery(
      data: MediaQueryData(disableAnimations: reducedMotion),
      child: Scaffold(body: Center(child: child)),
    ),
  );
}

double _pressScale(WidgetTester tester) {
  final Transform transform = tester.widget<Transform>(
    find.descendant(
      of: find.byType(VydraPressable),
      matching: find.byType(Transform),
    ),
  );
  return transform.transform.storage[0];
}

void main() {
  group('reel numbers stay exact', () {
    test('01 press sinks to 95%', () {
      expect(VydraMotion.pressScale, 0.95);
    });
    test('02 pull resistance is 35%', () {
      expect(VydraMotion.pullResistance, 0.35);
      expect(VydraMotion.pullOffset(100, atTop: true), 35);
      expect(VydraMotion.pullOffset(100, atTop: false), 100);
      expect(VydraMotion.pullOffset(-100, atTop: true), -100);
    });
    test('03 digits stagger 100ms apart', () {
      expect(VydraMotion.digitStagger, const Duration(milliseconds: 100));
    });
    test('04 drag lift is 105%', () {
      expect(VydraMotion.dragLiftScale, 1.05);
    });
    test('05 card expand is 350ms ease-out', () {
      expect(VydraMotion.expandDuration, const Duration(milliseconds: 350));
      expect(VydraMotion.expandCurve, Curves.easeOut);
    });
    test('06 success tick is 470ms, circle before tick', () {
      expect(VydraMotion.successDuration, const Duration(milliseconds: 470));
      expect(VydraMotion.successCircleProgress(0), 0);
      expect(VydraMotion.successTickProgress(0), 0);
      // Halfway through, the circle is nearly done and the
      // tick has not started.
      expect(VydraMotion.successCircleProgress(0.5), greaterThan(0.9));
      expect(VydraMotion.successTickProgress(0.5), 0);
      expect(VydraMotion.successCircleProgress(1), 1);
      expect(VydraMotion.successTickProgress(1), 1);
    });
  });

  test('02 pull physics resists only the top-edge pull-down', () {
    const VydraPullPhysics physics = VydraPullPhysics();
    final FixedScrollMetrics atTop = FixedScrollMetrics(
      minScrollExtent: 0,
      maxScrollExtent: 1000,
      pixels: 0,
      viewportDimension: 600,
      axisDirection: AxisDirection.down,
      devicePixelRatio: 1,
    );
    expect(physics.applyPhysicsToUserOffset(atTop, 100), 35);
    final FixedScrollMetrics midList = FixedScrollMetrics(
      minScrollExtent: 0,
      maxScrollExtent: 1000,
      pixels: 400,
      viewportDimension: 600,
      axisDirection: AxisDirection.down,
      devicePixelRatio: 1,
    );
    // Mid-list drags pass through the stock bouncing physics,
    // not the 35% resistance.
    expect(physics.applyPhysicsToUserOffset(midList, 100), 100);
  });

  testWidgets('01 press sinks to 0.95 and springs back to 1',
      (WidgetTester tester) async {
    await tester.pumpWidget(_host(
      VydraPressable(child: Container(width: 100, height: 50, color: Colors.white)),
    ));
    expect(_pressScale(tester), 1);
    final TestGesture gesture =
        await tester.startGesture(tester.getCenter(find.byType(VydraPressable)));
    await tester.pump(const Duration(milliseconds: 120));
    expect(_pressScale(tester), closeTo(0.95, 0.001));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(_pressScale(tester), closeTo(1, 0.001));
  });

  testWidgets('01 reduced motion never scales', (WidgetTester tester) async {
    await tester.pumpWidget(_host(
      VydraPressable(child: Container(width: 100, height: 50, color: Colors.white)),
      reducedMotion: true,
    ));
    final TestGesture gesture =
        await tester.startGesture(tester.getCenter(find.byType(VydraPressable)));
    await tester.pump(const Duration(milliseconds: 120));
    expect(_pressScale(tester), 1);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(_pressScale(tester), 1);
  });

  testWidgets('03 rolling number lands on the new digits',
      (WidgetTester tester) async {
    await tester.pumpWidget(_host(const VydraRollingNumber(value: 42, suffix: '%')));
    expect(find.text('4'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('%'), findsOneWidget);
    await tester.pumpWidget(_host(const VydraRollingNumber(value: 57, suffix: '%')));
    // Stagger: the second digit waits its 100ms.
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    expect(find.text('5'), findsOneWidget);
    expect(find.text('7'), findsOneWidget);
    expect(find.text('4'), findsNothing);
    expect(find.text('2'), findsNothing);
  });

  testWidgets('04 drag proxy lifts to 105% at full pickup',
      (WidgetTester tester) async {
    final AnimationController controller = AnimationController(
      vsync: const TestVSync(),
      value: 1,
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(_host(
      KeyedSubtree(
        key: const ValueKey<String>('proxy'),
        child: vydraDragLiftProxy(
          const SizedBox(width: 100, height: 40),
          0,
          controller,
        ),
      ),
    ));
    final Transform transform = tester.widget<Transform>(
      find.descendant(
        of: find.byKey(const ValueKey<String>('proxy')),
        matching: find.byType(Transform),
      ),
    );
    expect(transform.transform.storage[0], closeTo(1.05, 0.001));
  });

  testWidgets('05 expand grows to the child height in 350ms',
      (WidgetTester tester) async {
    Widget expand(bool open) => _host(
          VydraExpand(
            expanded: open,
            child: const SizedBox(width: 100, height: 80),
          ),
        );
    await tester.pumpWidget(expand(false));
    expect(tester.getSize(find.byType(VydraExpand)).height, 0);
    await tester.pumpWidget(expand(true));
    await tester.pump(const Duration(milliseconds: 175));
    final double mid = tester.getSize(find.byType(VydraExpand)).height;
    // Ease-out: past halfway by the halfway moment.
    expect(mid, greaterThan(40));
    expect(mid, lessThan(80));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(VydraExpand)).height, 80);
  });

  testWidgets('06 success tick mounts and settles',
      (WidgetTester tester) async {
    await tester.pumpWidget(_host(const VydraSuccessTick(size: 20)));
    expect(find.byType(VydraSuccessTick), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 235));
    await tester.pumpAndSettle();
    expect(find.byType(VydraSuccessTick), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('06 reduced motion shows the settled tick at once',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(const VydraSuccessTick(size: 20), reducedMotion: true),
    );
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);
    expect(tester.takeException(), isNull);
  });
}
