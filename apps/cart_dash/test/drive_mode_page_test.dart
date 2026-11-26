import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

// Controller › Mode: shows the verified mode, changes it only after the
// owner confirms, and says why when it can't.

void main() {
  Future<(DashController, GoldenTuningIo)> open(WidgetTester tester,
      {bool writable = true}) async {
    final io = GoldenTuningIo()
      ..unavailable = writable ? null : 'this build is read-only';
    final b = FakeBackend()
      ..driveModes =
          DriveModeService(io, MemoryTuningBaselineStore(durable: true));
    final c =
        await pumpDash(tester, controllerFor(b, app: 'builtin.controller'));
    await tester.tap(find.descendant(
        of: find.byKey(const Key('controller.tabs')),
        matching: find.text('Mode')));
    await settle(tester);
    return (c, io);
  }

  String headline(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const Key('mode.headline'))).data!;

  bool enabled(WidgetTester tester, DriveMode m) =>
      tester
          .widget<OutlinedButton>(find.byKey(Key('mode.${m.name}')))
          .onPressed !=
      null;

  testWidgets('no controller: nothing to change', (tester) async {
    final c = await pumpDash(
        tester, controllerFor(FakeBackend(), app: 'builtin.controller'));
    await tester.tap(find.descendant(
        of: find.byKey(const Key('controller.tabs')),
        matching: find.text('Mode')));
    await settle(tester);
    expect(find.byKey(const Key('mode.detail')), findsOneWidget);
    for (final m in DriveMode.values) {
      expect(enabled(tester, m), isFalse, reason: m.name);
    }
    c.dispose();
  });

  testWidgets('a read-only build: the mode is shown, the buttons are off',
      (tester) async {
    final (c, _) = await open(tester, writable: false);
    expect(headline(tester), 'Standard');
    expect(tester.widget<Text>(find.byKey(const Key('mode.detail'))).data,
        contains('read-only'));
    expect(enabled(tester, DriveMode.sport), isFalse);
    c.dispose();
  });

  testWidgets('Sport after confirming; Cancel changes nothing', (tester) async {
    final (c, io) = await open(tester);
    expect(headline(tester), 'Standard');
    expect(enabled(tester, DriveMode.standard), isFalse, reason: 'current');

    await tester.tap(find.byKey(const Key('mode.sport')));
    await settle(tester);
    expect(find.byKey(const Key('mode.confirm')), findsOneWidget);
    await tester.tap(find.byKey(const Key('mode.cancel')));
    await settle(tester);
    expect(io.writes, isEmpty);

    await tester.tap(find.byKey(const Key('mode.sport')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('mode.go')));
    await settle(tester);
    expect(io.writes, hasLength(4));
    expect(headline(tester), 'Sport');
    c.dispose();
  });

  testWidgets('refused (park brake off): says why, stays put', (tester) async {
    final (c, io) = await open(tester);
    io.park = false;
    await tester.tap(find.byKey(const Key('mode.ludicrous')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('mode.go')));
    await settle(tester);
    expect(io.writes, isEmpty);
    expect(headline(tester), 'Standard');
    expect(tester.widget<Text>(find.byKey(const Key('mode.detail'))).data,
        contains('park brake is off'));
    c.dispose();
  });
}
