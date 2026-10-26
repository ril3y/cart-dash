// The charge animation behind the cart: bands rise in the arch only while
// the charger reports (fresh) that it is charging; plugged-in-but-idle,
// stale or reduced motion shows the static level.
import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

StageFillPainter level(WidgetTester tester) => tester
    .widget<CustomPaint>(find.byKey(const Key('stage.chargeFlow')))
    .painter! as StageFillPainter;

/// Past the charger scope's 2 Hz batching.
Future<void> frames(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.pump(const Duration(milliseconds: 250));
  }
}

/// Bulk charging (no equalize breathing): the surge alone.
Map<String, Object?> bulk() =>
    {...equalizing(), Keys.chargerStage: 'bulk', Keys.chargerPhase: 1};

void main() {
  testWidgets('the level surges while charging and stops when it stops',
      (tester) async {
    final b = FakeBackend(values: bulk());
    final c = await pumpDash(tester, controllerFor(b));

    var p = level(tester);
    expect(p.surge, isTrue);
    expect(p.breathe, isFalse);
    expect(p.animated, isTrue);
    expect(p.level, closeTo(.98, 1e-9));
    final before = p.phase!.value;
    await tester.pump(const Duration(milliseconds: 400));
    expect(level(tester).phase!.value, isNot(before), reason: 'it moves');
    expect(tester.binding.hasScheduledFrame, isTrue);

    // Still plugged in, no longer charging: the static level.
    b.put({Keys.chargerCharging: false});
    await frames(tester);
    p = level(tester);
    expect(p.phase, isNull);
    expect(p.animated, isFalse);
    expect(p.level, closeTo(.98, 1e-9));
    expect(tester.binding.hasScheduledFrame, isFalse, reason: 'no ticker');

    // Charging again, then the flag goes stale: static again.
    b.put({Keys.chargerCharging: true});
    await frames(tester);
    expect(level(tester).animated, isTrue);
    b.put({Keys.chargerCharging: true}, stale: {Keys.chargerCharging});
    await frames(tester);
    expect(level(tester).phase, isNull);
    expect(tester.binding.hasScheduledFrame, isFalse);
    c.dispose();
  });

  testWidgets('not charging: no level and no ticker', (tester) async {
    final b = FakeBackend(values: parked());
    final c = await pumpDash(tester, controllerFor(b));
    expect(find.byKey(const Key('stage.chargeFlow')), findsNothing);
    expect(tester.binding.hasScheduledFrame, isFalse);
    c.dispose();
  });

  testWidgets('reduced motion: the static fill, no ticker', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final b = FakeBackend(values: equalizing());
    final c = await pumpDash(tester, controllerFor(b));
    final p = level(tester);
    expect(p.surge, isTrue, reason: 'charging');
    expect(p.phase, isNull);
    expect(p.animated, isFalse);
    expect(p.level, closeTo(.98, 1e-9));
    expect(p.pulse, 1, reason: 'the full static level');
    await frames(tester);
    expect(tester.binding.hasScheduledFrame, isFalse);
    c.dispose();
  });

  testWidgets('app hidden: the surge pauses, and resumes in front',
      (tester) async {
    final b = FakeBackend(values: bulk());
    final c = await pumpDash(tester, controllerFor(b));
    expect(level(tester).animated, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    expect(level(tester).phase, isNull);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(level(tester).animated, isTrue);
    c.dispose();
  });
}
