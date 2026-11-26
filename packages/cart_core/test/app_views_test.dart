// Read-only views for the Flutter app: bundled assets, fault catalog and
// history (with the controller's snapshots), battery health from charger_health.
import 'dart:convert';
import 'dart:io';

import 'package:cart_core/cart_core.dart';
import 'package:cart_core/io.dart';
import 'package:lester_protocol/lester_protocol.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  late CartAssets assets;
  setUpAll(() async => assets = await loadPackageAssets());

  group('bundled assets', () {
    test('every bundle file exists in its package', () async {
      final src = await bundledAssetSources();
      expect(src.keys, unorderedEquals(CartAssets.bundleFiles.keys));
      for (final p in src.values) {
        expect(File(p).existsSync(), isTrue, reason: p);
      }
    });

    test('fromReader loads tables and the sim seed through one reader',
        () async {
      final src = await bundledAssetSources();
      final read = <String>[];
      final a = await CartAssets.fromReader((p) {
        read.add(p);
        final f = src[p];
        if (f == null) throw StateError('not bundled: $p');
        return File(f).readAsString();
      });
      expect(a.simSeedJson, isNotEmpty);
      final core = CartCore.create(config: const SourceConfig(), assets: a);
      final cat = await core.faultCatalog();
      expect(cat.table, 'TFW-P0301');
      expect(read, contains('excar_tables/faults/TFW-P0301.json'));
    });
  });

  group('fault catalog', () {
    test('names, effects and remedies by code', () async {
      final core =
          CartCore.create(config: const SourceConfig(), assets: assets);
      final cat = await core.faultCatalog();
      final bms = cat[1]!;
      expect(bms.name, 'BMS Error');
      expect(bms.remedy, contains('BMS Fault'));
      expect(bms.effect, contains('ShutdownMotor'));
      expect(bms.isFault, isTrue);
      expect(cat.byCode.length, greaterThan(40));
    });
  });

  test('fault history from the simulated controller, oldest first', () async {
    final core = CartCore.create(
        config: const SourceConfig(scenario: SimScenario.charging),
        assets: assets);
    expect(core.readFaultHistory, throwsStateError);
    core.start();
    await waitFor(() => core.bus.text(Keys.ctrlLink) == 'connected',
        what: 'controller', timeout: const Duration(seconds: 10));
    final h = await core.readFaultHistory();
    final all = [...h.faults, ...h.alarms];
    expect(all, isNotEmpty);
    for (final list in [h.faults, h.alarms]) {
      for (var i = 0; i < list.length; i++) {
        expect(list[i].order, i);
        expect(list[i].approxRuntime, startsWith('approx. '));
      }
    }
    // Snapshots come through, and the cache round-trips everything.
    final uv = h.faults.first;
    expect(uv.snapshot!.packVolts, 0.87);
    expect(uv.snapshot!.packAmps, 157.5);
    expect(h.table, isNotNull);
    final again = FaultHistoryView.fromJson(
        jsonDecode(jsonEncode(h.toJson())) as Map<String, Object?>,
        await core.faultCatalog());
    expect(again.readAt, h.readAt);
    expect(
        again.faults.map((e) => e.toJson()), h.faults.map((e) => e.toJson()));
    expect(
        again.alarms.map((e) => e.toJson()), h.alarms.map((e) => e.toJson()));
    expect(again.faultCounts, h.faultCounts);
    expect(again.alarmCounts, h.alarmCounts);
    expect(again.faults.first.info?.name, uv.info?.name);
    await core.stop();
  }, timeout: const Timeout(Duration(seconds: 30)));

  group('drive modes through CartCore (the real proxy)', () {
    test(
        'writes built in: available, commissioned, and a change reaches the '
        'interlocks (the vendor-default inputs are unverified, so it stops '
        'there)', () async {
      final core = CartCore.create(
          config: const SourceConfig(),
          assets: assets,
          controllerWrites: true,
          tuningStore: MemoryTuningBaselineStore(durable: true));
      core.start();
      await waitFor(() => core.bus.text(Keys.ctrlLink) == 'connected',
          what: 'controller', timeout: const Duration(seconds: 10));
      final s = await core.driveModes.refresh();
      expect(s, isA<DriveModeVerified>(),
          reason: 'not "unavailable": a present source with writes built in');
      expect((s as DriveModeVerified).mode, DriveMode.standard);
      final a = await core.driveModes.apply(DriveMode.sport);
      expect((a as DriveModeVerified).mode, DriveMode.standard);
      expect(a.note, startsWith('not changed'));
      await core.stop();
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('the default (no controller writes): shown, read-only', () async {
      final core = CartCore.create(
          config: const SourceConfig(),
          assets: assets,
          tuningStore: MemoryTuningBaselineStore(durable: true));
      core.start();
      await waitFor(() => core.bus.text(Keys.ctrlLink) == 'connected',
          what: 'controller', timeout: const Duration(seconds: 10));
      final s = await core.driveModes.refresh();
      expect((s as DriveModeUnavailable).reason, contains('read-only'));
      expect(s.mode, DriveMode.standard);
      await core.stop();
    }, timeout: const Timeout(Duration(seconds: 30)));
  });

  group('battery health', () {
    test('sim history gives a grade, lines and a cycle series', () async {
      final core =
          CartCore.create(config: const SourceConfig(), assets: assets);
      final v = await core.batteryHealth();
      expect(v.cycles, hasLength(30));
      expect(v.cycles.first.chargeId, lessThan(v.cycles.last.chargeId));
      expect(v.grade, isNotNull);
      expect(['A', 'B', 'C', 'D'], contains(v.grade));
      expect(v.gradeLabel, isNotEmpty);
      expect(v.wateringLine, 'Log your last watering to get reminders');
      expect(v.equalizeLine, startsWith('Last equalize'));
      expect(v.source, contains('sim'));
    });

    test('a logged watering drives the watering line', () async {
      final core = CartCore.create(
          config: const SourceConfig(),
          assets: assets,
          clock: () => DateTime(2026, 10, 17));
      final v = await core.batteryHealth(
          watering: [WateringLog(DateTime(2026, 10, 7), chargeCount: 28)]);
      expect(v.wateringLine, 'Check water in 20 days or 8 charges');
      expect(v.wateringOverdue, isFalse);
      final late = await core.batteryHealth(
          watering: [WateringLog(DateTime(2026, 8, 1), chargeCount: 2)]);
      expect(late.wateringLine, 'Water check is due now');
      expect(late.wateringOverdue, isTrue);
    });

    test('grade mapping', () {
      expect(BatteryHealthView.labelFor(null), 'Not enough history yet');
      expect(BatteryHealthView.labelFor('A'), 'Healthy');
      expect(BatteryHealthView.labelFor('D'), 'Act soon');
    });

    test('live charger: history sync is not wired in M0', () {
      final core = CartCore.create(
          config: const SourceConfig(charger: SourceMode.live),
          assets: assets,
          liveChargerTransport: SimulatedCharger.new);
      expect(core.batteryHealth(), throwsUnsupportedError);
    });
  });
}
