// Settings › Faults: the cached history, automatic reads, mileage from the
// odometer log, what the dash saw live, and the detail view.
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/bus_model.dart';
import 'package:cart_dash/src/faults/fault_log.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'helpers.dart';

const _live = SourceConfig(excar: SourceMode.bridge, charger: SourceMode.live);

/// The bridge-climb record from 2026-10-18 plus a key-on record before it.
FaultHistoryView climbHistory() => FaultHistoryView(
      readAt: kNow,
      faults: const [],
      alarms: [
        FaultHistoryEntry(
            alarm: true,
            order: 0,
            slot: 7,
            code: 23,
            subcode: 1,
            runtimeSeconds: 306302, // 85:05:02, key-on
            mcState: 2,
            snapshot: const FaultSnapshot(
                packVolts: 50.33,
                packAmps: 0,
                motorRpm: 0,
                motorAmps: 0,
                motorTempC: 31,
                igbtTempC: 28),
            info: kCatalog[23]),
        FaultHistoryEntry(
            alarm: true,
            order: 1,
            slot: 8,
            code: 23,
            subcode: 1,
            runtimeSeconds: 306563, // 85:09:23, the climb
            mcState: 6,
            snapshot: const FaultSnapshot(
                packVolts: 38.97,
                packAmps: 179.8,
                motorRpm: 1674,
                motorAmps: 212.5,
                motorTempC: 37,
                igbtTempC: 34),
            info: kCatalog[23]),
      ],
      alarmCounts: const {23: 5},
      table: 'TFW-P0301',
    );

void main() {
  late SharedPreferencesAsync prefs;
  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    prefs = SharedPreferencesAsync();
  });

  Future<void> idle() => Future<void>.delayed(Duration.zero);

  test('a real read is saved and shown again after a restart', () async {
    final b = FakeBackend(config: _live, history: climbHistory());
    final log = await FaultLog.load(prefs, clock: () => kNow);
    final bus = BusModel(b.bus);
    log.attach(b, bus);
    await log.read();
    expect(log.history!.alarms, hasLength(2));
    await idle();
    log.dispose();

    final again = await FaultLog.load(prefs, clock: () => kNow);
    again.attach(FakeBackend(config: _live), bus);
    await idle();
    final h = again.history!;
    expect(h.readAt, kNow);
    expect(h.alarms.last.snapshot!.packVolts, 38.97);
    expect(h.countFor(h.alarms.last), 5);
    expect(h.alarms.last.info?.name, 'UnderVoltageCutback');
    again.dispose();
    bus.dispose();
  });

  test('a simulated read is never saved', () async {
    final b = FakeBackend(history: climbHistory()); // sim
    final log = await FaultLog.load(prefs);
    final bus = BusModel(b.bus);
    log.attach(b, bus);
    await log.read();
    expect(log.history, isNotNull);
    await idle();
    expect(await prefs.getString(FaultLog.historyKey), isNull);
    // Back on real data: nothing cached yet.
    log.attach(FakeBackend(config: _live), bus);
    expect(log.history, isNull);
    log.dispose();
    bus.dispose();
  });

  test('a failed read keeps the last history and says why', () async {
    final log = await FaultLog.load(prefs);
    final bus = BusModel(FakeBackend(config: _live).bus);
    log.attach(FakeBackend(config: _live, history: climbHistory()), bus);
    await log.read();
    log.attach(FakeBackend(config: _live), bus); // history: throws
    await log.read();
    expect(log.history, isNotNull);
    expect('${log.error}', contains('not connected'));
    log.dispose();
    bus.dispose();
  });

  testWidgets(
      'odometer log: exact near a point, interpolated between, '
      'unknown outside', (tester) async {
    final b = FakeBackend(config: _live, values: parked());
    final bus = BusModel(b.bus);
    final log = FaultLog.memory();
    log.attach(b, bus);
    for (final (h, km) in [(85.00, 230.0), (85.10, 233.0), (85.20, 236.0)]) {
      b.put({Keys.ctrlOperatingHours: h, Keys.ctrlOdometerKm: km});
      await tester.pump(const Duration(milliseconds: 600));
    }
    expect(log.odometerLog.map((p) => p.km), [230.0, 233.0, 236.0]);
    final exact = log.mileageAt((85.10 * 3600).round())!;
    expect(exact.exact, isTrue);
    expect(exact.km, 233.0);
    final mid = log.mileageAt((85.15 * 3600).round())!;
    expect(mid.exact, isFalse);
    expect(mid.km, closeTo(234.5, 0.01));
    expect(log.mileageAt((74.87 * 3600).round()), isNull);
    log.dispose();
    bus.dispose();
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets(
      'a new active alarm records what the dash saw and reads the '
      'history', (tester) async {
    final b = FakeBackend(
        config: _live,
        values: {
          ...parked(),
          Keys.ctrlOperatingHours: 85.15,
          Keys.ctrlOdometerKm: 238.0,
        },
        history: climbHistory());
    final bus = BusModel(b.bus);
    final log = FaultLog.memory(clock: () => kNow);
    log.attach(b, bus);
    await tester.pump(const Duration(seconds: 3)); // connect read
    final before = b.historyReads;
    b.put({Keys.speedMph: 8.0, Keys.packVoltage: 39.1});
    await tester.pump(const Duration(milliseconds: 600));
    b.put({
      Keys.alarmCodes: [23]
    });
    await tester.pump(const Duration(milliseconds: 600));
    expect(log.events, hasLength(1));
    expect(log.events.single.code, 23);
    expect(log.events.single.km, 238.0);
    expect(log.events.single.mph, 8.0);
    await tester.pump(const Duration(seconds: 3));
    expect(b.historyReads, before + 1);
    final climb = log.history!.alarms.last;
    expect(log.eventFor(climb), isNotNull);
    log.dispose();
    bus.dispose();
  });

  testWidgets('tapping a record shows its snapshot, count and voltage drop',
      (tester) async {
    final b =
        FakeBackend(config: _live, values: parked(), history: climbHistory());
    final c = await pumpDash(tester, controllerFor(b, app: 'builtin.settings'));
    await c.faultLog.read();
    await tester.tap(find.byKey(const Key('settings.page.faults')));
    await settle(tester);
    expect(find.textContaining('38.97'), findsNothing); // list: 39.0 V
    expect(find.textContaining('39.0 V'), findsOneWidget);
    await tester.tap(find.byKey(const Key('faults.history.a1')));
    await settle(tester);
    expect(find.text('Under voltage cutback'), findsOneWidget);
    expect(find.textContaining('happened 5 times in total'), findsOneWidget);
    expect(find.text('38.97 V'), findsOneWidget);
    expect(find.text('179.8 A'), findsOneWidget);
    expect(find.text('1674 rpm'), findsOneWidget);
    expect(find.text('forward'), findsOneWidget);
    expect(find.textContaining('mph'), findsNothing);
    expect(find.textContaining('Controller state'), findsNothing);
    final sag =
        tester.widget<Text>(find.byKey(const Key('fault.detail.sag'))).data!;
    expect(sag, contains('From 50.3 V resting (at 85:05:02 key-on)'));
    expect(sag, contains('about 63 mΩ'));
    // No odometer log for that time: no mileage line at all.
    expect(find.byKey(const Key('fault.detail.mileage')), findsNothing);
    await tester.scrollUntilVisible(
        find.textContaining('Normal operation'), 200);
    expect(find.textContaining('Normal operation'), findsOneWidget);
    // Back to the list, still cached.
    await tester.tap(find.byKey(const Key('pane.back')));
    await settle(tester);
    expect(find.byKey(const Key('faults.history.a1')), findsOneWidget);
    await tester.pump(const Duration(seconds: 3)); // the on-connect read
    c.dispose();
  });

  testWidgets('a reading near 0 V under load is a dropout, not a sag',
      (tester) async {
    FaultHistoryEntry uv(int order, int t, double v, double a, double rpm) =>
        FaultHistoryEntry(
            alarm: false,
            order: order,
            slot: order,
            code: 17,
            subcode: 1,
            runtimeSeconds: t,
            mcState: 6,
            snapshot: FaultSnapshot(
                packVolts: v,
                packAmps: a,
                motorRpm: rpm,
                motorAmps: 83,
                motorTempC: 30,
                igbtTempC: 31),
            info: kCatalog[17]);
    // The K706 cart's pair at 74:52:39 and 3 s later.
    final h = FaultHistoryView(
        readAt: kNow,
        faults: [
          uv(0, 269559, 0.87, 157.5, 69),
          uv(1, 269562, 30.2, 77.2, -216)
        ],
        alarms: const [],
        table: 'TFW-P0301');
    final b = FakeBackend(config: _live, values: parked(), history: h);
    final c = await pumpDash(tester, controllerFor(b, app: 'builtin.settings'));
    await c.faultLog.read();
    await tester.tap(find.byKey(const Key('settings.page.faults')));
    await settle(tester);
    Future<String> sagOf(String key) async {
      await tester.tap(find.byKey(Key(key)));
      await settle(tester);
      final s =
          tester.widget<Text>(find.byKey(const Key('fault.detail.sag'))).data!;
      await tester.tap(find.byKey(const Key('pane.back')));
      await settle(tester);
      return s;
    }

    final first = await sagOf('faults.history.f0');
    expect(first, contains('not a voltage sag'));
    expect(first, isNot(contains('mΩ')));
    final second = await sagOf('faults.history.f1');
    expect(second, startsWith('3 s after a dropout to 0.87 V'));
    expect(second, isNot(contains('mΩ')));
    await tester.pump(const Duration(seconds: 3));
    c.dispose();
  });
}
