import 'package:cart_setup/cart_setup.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

import 'helpers.dart';
import 'setup_page_fixture.dart';

Future<void> _tap(WidgetTester tester, Finder target) async {
  if (target.evaluate().isEmpty) {
    await tester.scrollUntilVisible(target, 180,
        scrollable: find.byType(Scrollable).last);
  }
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

void main() {
  testWidgets(
      'Settings opens the saved setup; pack edits stay in the draft until Apply',
      (tester) async {
    final dash = setupPageController(page: '');
    try {
      await pumpDash(tester, dash);
      await _tap(tester, find.byKey(const Key('settings.page.cartsetup')));
      expect(find.text('Cart setup'), findsOneWidget);
      await _tap(tester, find.byKey(const Key('setup.tile.pack')));
      await _tap(tester, find.byKey(const Key('setup.chemistry.lithium')));
      expect(dash.activeSetup!.pack.chemistry, Chemistry.flooded);
      await _tap(tester, find.byTooltip('Increase Rated capacity'));
      final increased = dash.activeSetup!.pack.ratedAh + 5;
      expect(find.text('${increased.toInt()} Ah'), findsOneWidget);
      await _tap(tester, find.byKey(const Key('setup.voltage.custom')));
      await tester.enterText(find.byType(TextField), '999');
      await tester.pump();
      expect(find.text('Enter 6 to 150 V'), findsOneWidget);
      expect(
          tester
              .widget<FilledButton>(
                  find.widgetWithText(FilledButton, 'Use voltage'))
              .onPressed,
          isNull);
      await tester.enterText(find.byType(TextField), '51.2');
      await tester.pump();
      await _tap(tester, find.text('Use voltage'));
      await _tap(tester, find.byKey(const Key('pane.back')));
      expect(find.text('51.2 V · LiFePO₄'), findsOneWidget);
      await _tap(tester, find.byKey(const Key('pane.back')));
      await _tap(tester, find.text('Keep editing'));
      expect(find.text('51.2 V · LiFePO₄'), findsOneWidget);
      await _tap(tester, find.byKey(const Key('pane.back')));
      await _tap(tester, find.text('Discard'));
      expect(dash.activeSetup!.pack.chemistry, Chemistry.flooded);
      expect(dash.settingsPage, isNull);
    } finally {
      await tester.pumpWidget(const SizedBox());
      dash.dispose();
      await tester.pump();
    }
  });

  testWidgets('an explicit ACC choice reaches the durable Apply receipt',
      (tester) async {
    final dash = setupPageController();
    try {
      await pumpDash(tester, dash);
      final before = dash.setupRevision;
      await _tap(tester, find.byKey(const Key('setup.tile.acc')));
      await _tap(tester, find.byKey(const Key('setup.acc.followsKey')));
      await _tap(tester, find.byKey(const Key('setup.apply')));
      await _tap(
          tester,
          find.descendant(
              of: find.byType(AlertDialog), matching: find.text('Apply')));
      expect(find.text('Setup applied.'), findsOneWidget);
      expect(dash.setupRevision, before + 1);
      expect(dash.sessionLog.store.setupEditHistory().fields,
          contains('accWiring'));
    } finally {
      await tester.pumpWidget(const SizedBox());
      dash.dispose();
      await tester.pump();
    }
  });

  testWidgets('fresh real GPS motion hides setup when controller speed is zero',
      (tester) async {
    final dash = setupPageController();
    try {
      await pumpDash(tester, dash);
      final backend = dash.backend as FakeBackend;
      backend.put({Keys.gpsSpeedMph: 8.0},
          at: kNow.subtract(const Duration(days: 1)),
          quality: SignalQuality.live);
      expect(dash.setupMoving, isFalse);
      backend.put({Keys.gpsSpeedMph: 9.0},
          at: kNow.add(const Duration(days: 1)), quality: SignalQuality.live);
      expect(dash.setupMoving, isFalse);
      backend
          .put({Keys.gpsSpeedMph: 7.0}, at: kNow, quality: SignalQuality.live);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(dash.setupMoving, isTrue);
      expect(find.text('Park to use Cart setup'), findsOneWidget);
      expect(find.byKey(const Key('setup.tile.pack')), findsNothing);
    } finally {
      await tester.pumpWidget(const SizedBox());
      dash.dispose();
      await tester.pump();
    }
  });

  testWidgets('movement covers an open pack editor and its voltage dialog',
      (tester) async {
    final dash = setupPageController();
    try {
      await pumpDash(tester, dash);
      await _tap(tester, find.byKey(const Key('setup.tile.pack')));
      await _tap(tester, find.byKey(const Key('setup.voltage.custom')));
      (dash.backend as FakeBackend)
          .put({Keys.speedMph: 8.0}, at: kNow.add(const Duration(seconds: 1)));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(dash.bus.moving, isTrue);
      expect(find.byType(TextField), findsNothing);
      expect(find.text('Park to use Cart setup'), findsWidgets);
      await _tap(tester, find.text('Close'));
      expect(find.byKey(const Key('setup.apply')), findsNothing);
      expect(find.text('Park to use Cart setup'), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox());
      dash.dispose();
      await tester.pump();
    }
  });
}
