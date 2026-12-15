import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/main.dart' show makeBackend;
import 'package:cart_dash/src/backend.dart';
import 'package:cart_dash/src/controller/controller_writes.dart';
import 'package:cart_dash/src/head_unit/units/qf/qf_acc.dart';
import 'package:cart_dash/src/setup/charger_selection.dart';
import 'package:cart_dash/src/setup/setup_profile.dart';
import 'package:cart_setup/cart_setup.dart';
import 'package:flutter_test/flutter_test.dart';

import '../tool/bundle_sources.dart';
import 'helpers.dart';
import 'quiet_ble.dart';

Future<void> waitFor(bool Function() ready) async {
  final deadline = Stopwatch()..start();
  while (!ready()) {
    if (deadline.elapsed > const Duration(seconds: 8)) {
      fail('Timed out waiting for simulated readings');
    }
    await Future<void>.delayed(const Duration(milliseconds: 40));
  }
}

class _EstimateStore implements BatteryEstimateStore {
  int reads = 0;

  @override
  Future<Map<String, Object?>?> read() async {
    reads++;
    return null;
  }

  @override
  Future<void> write(Map<String, Object?> state) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late CartAssets assets;
  late CartSetup owner;
  setUpAll(() async {
    final files = bundleSources();
    assets = await CartAssets.fromReader(
        (p) => Future.value(File(files[p]!).readAsStringSync()));
    owner = setupFromLegacy(
            jsonDecode(loadProfileJson()) as Map<String, dynamic>,
            const LegacySettings(
                relayMode: 'sim',
                chargerId: 'fixture',
                chargerName: 'Summit II'))
        .setup;
  });

  test(
      'controller-less estimates persist only with an exclusively live charger',
      () async {
    final setup = owner.copyWith(controller: const ControllerSetup.none());
    useQuietBle();
    final ble = chargerBleForSetup(setup);
    try {
      for (final chargerMode in [SourceMode.live, SourceMode.sim]) {
        for (final withMonitor in [false, true]) {
          final store = _EstimateStore();
          final b = makeBackend(SourceConfig(charger: chargerMode), assets,
              setup: withMonitor
                  ? setup.copyWith(
                      monitor: const MonitorSetup(
                          kind: MonitorKind.bms, pack: 'main'))
                  : setup,
              charger: ble.connector,
              monitorAdapter:
                  withMonitor ? PushedPackAdapter(PackRole.bms) : null,
              batteryStore: store);
          try {
            // Exercise the real wiring without connecting to Bluetooth.
            await b.setChargerReleased(true);
            b.start();
            await Future<void>.delayed(Duration.zero);
            expect(store.reads,
                chargerMode == SourceMode.live && !withMonitor ? 1 : 0);
          } finally {
            await b.dispose();
          }
        }
      }
    } finally {
      ble.dispose();
    }
  });

  test('migrated owner setup preserves the simulated bus and inputs', () async {
    const config = SourceConfig(relay: RelayMode.sim);
    final profile = loadProfile();
    final applied = cartProfileForSetup(profile, owner);
    expect(applied.inputs!.sources, profile.inputs!.sources);
    expect(applied.inputs!.controller, profile.inputs!.controller);
    final legacy = makeBackend(config, assets,
        cartInputs: profile.inputs,
        pack: profile.battery.model(invertCurrent: profile.invertPackCurrent),
        clock: () => kNow,
        simElapsed: () => Duration.zero);
    final migrated = makeBackend(config, assets,
        setup: owner,
        cartInputs: applied.inputs,
        pack: applied.battery.model(invertCurrent: applied.invertPackCurrent),
        clock: () => kNow,
        simElapsed: () => Duration.zero);
    try {
      expect(migrated.compositionIssues, isEmpty);
      legacy.start();
      migrated.start();
      bool settled(DashBackend b) =>
          b.bus.latest(Keys.ctrlInputMap) != null &&
          b.bus.latest(Keys.chargerAcPresent) != null &&
          b.bus.latest(Keys.relayLink)?.value == 'ready' &&
          b.bus.latest('accessory.light.running') != null &&
          b.bus.latest(Keys.batteryDeviceSocPct) != null;
      await waitFor(() => settled(legacy) && settled(migrated));
      Map<String, List<Object?>> readings(DashBackend b) => {
            for (final e in b.bus.snapshot().entries)
              e.key: [
                e.value.value,
                e.value.quality.name,
                e.value.source,
                e.value.unit
              ]
          };
      expect(migrated.bus.latest(Keys.ctrlInputMap)?.value, 'cart-profile');
      expect(migrated.bus.latest(Keys.ctrlLink)?.value, 'connected');
      expect(migrated.bus.latest(Keys.chargerLink)?.value, 'ready');
      expect(migrated.bus.latest(Keys.relayLink), isNotNull);
      // Each driver completes its first polling cycle independently. Compare
      // full snapshots once both have observed the same frozen simulation.
      var before = readings(legacy);
      var after = readings(migrated);
      try {
        await waitFor(() {
          before = readings(legacy);
          after = readings(migrated);
          return equals(before).matches(after, {});
        });
      } finally {
        expect(after, before);
      }
      expect(migrated.historySources, isEmpty);
      final devices = migrated.devices;
      expect(devices.map((d) => d.role), DashDeviceRole.values);
      final charger =
          devices.singleWhere((d) => d.role == DashDeviceRole.charger);
      expect(charger.label, 'Summit II');
      expect(charger.packId, 'main');
      expect(charger.state, DashDeviceState.ready);
      expect(devices.clear, throwsUnsupportedError);
    } finally {
      await legacy.dispose();
      await migrated.dispose();
    }
  });

  test('a measured BMS reading replaces a conflicting Lester estimate',
      () async {
    final setup = owner.copyWith(
        monitor: const MonitorSetup(kind: MonitorKind.bms, pack: 'main'));
    final input = PushedPackAdapter(PackRole.bms);
    final b = makeBackend(
        const SourceConfig(scenario: SimScenario.charging), assets,
        setup: setup,
        monitorAdapter: input,
        clock: () => kNow,
        simElapsed: () => Duration.zero);
    try {
      b.start();
      await waitFor(() => b.bus.latest(Keys.batterySocPct)?.asDouble != null);
      final chargerEstimate = b.bus.latest(Keys.batterySocPct)!.asDouble!;
      expect(b.bus.latest(Keys.batteryDeviceSocRole)?.value, 'charger');
      expect(b.bus.latest(Keys.batterySocSource)?.value, 'estimate');
      final measured = chargerEstimate > 50 ? 27.0 : 73.0;
      input.push(PackReading(
          at: kNow,
          source: 'fixture.bms',
          soc: measured,
          socKind: SocKind.measured));
      await waitFor(
          () => b.bus.latest(Keys.batterySocPct)?.asDouble == measured);
      expect(b.bus.latest(Keys.batterySocSource)?.value, 'bms');
      expect(b.bus.latest(Keys.batterySocAnchor)?.value, 'measured');
    } finally {
      await b.dispose();
    }
  });

  test(
      'the pinned-cable read-only notice appears only on a live controller in a tuning build',
      () {
    final pinned = owner.copyWith(
        controller: ControllerSetup.excar(
            pack: 'main',
            cable: const UsbCable(vid: 0x0403, pid: 0x6001),
            driver: owner.controller.driver));
    for (final config in [
      const SourceConfig(excar: SourceMode.live),
      const SourceConfig()
    ]) {
      for (final setup in [owner, pinned]) {
        final b = makeBackend(config, assets,
            setup: setup,
            serial: SerialConnector(() async =>
                throw StateError('test connector must never open')));
        final notice =
            b.compositionIssues.where((i) => i.contains('pinned USB cable'));
        expect(
            notice.isNotEmpty,
            kControllerWrites &&
                config.excar == SourceMode.live &&
                identical(setup, pinned));
        if (notice.isNotEmpty) expect(notice.single, contains('read-only'));
      }
    }
  });

  test('the app forwards the physical ACC input on a controllerless cart',
      () async {
    final events = StreamController<bool?>.broadcast(sync: true);
    final input = QfAccInput(events: events.stream);
    final setup = CartSetup(pack: owner.pack, accWiring: AccWiring.followsKey);
    final b =
        makeBackend(const SourceConfig(), assets, setup: setup, acc: input);
    try {
      b.start();
      events.add(true);
      await waitFor(() => b.bus.latest(Keys.bodyAcc)?.asBool ?? false);
      expect(b.bus.latest(Keys.bodyAcc)!.quality, SignalQuality.live);
      expect(b.bus.latest(Keys.bodyAcc)!.source, 'hu.acc');
      expect(b.bus.latest(Keys.ctrlKsiVoltage), isNull);
    } finally {
      await b.dispose();
      await events.close();
    }
  });

  test('an absent charger publishes no keys and cannot issue a command',
      () async {
    final setup = owner.copyWith(
        charger: const ChargerSetup.none(), relayBox: RelayBoxKind.none);
    // The absent charger has no transport, even if Live remains selected.
    final b = makeBackend(const SourceConfig(charger: SourceMode.live), assets,
        setup: setup);
    try {
      b.start();
      await waitFor(() => b.bus.latest(Keys.ctrlLink)?.value == 'connected');
      expect(b.bus.snapshot().keys.where((k) => k.startsWith('charger.')),
          isEmpty);
      expect(b.historySources, isEmpty);
      final gate = b.claimChargerCommands();
      for (final command in ChargerCommand.values) {
        expect(gate.blockedReason(command), 'No charger on this cart');
      }
      expect(
          b.devices.singleWhere((d) => d.role == DashDeviceRole.charger).state,
          DashDeviceState.absent);
      expect(b.compositionIssues, isEmpty);
    } finally {
      await b.dispose();
    }
  });

  test(
      'external and BMS-managed chargers retain their declared kinds without a Lester link',
      () async {
    for (final kind in [ChargerKind.external, ChargerKind.bmsManaged]) {
      final setup = CartSetup(
          pack: owner.pack,
          charger: ChargerSetup(kind: kind, pack: 'main'),
          monitor: const MonitorSetup(kind: MonitorKind.bms, pack: 'main'));
      final backend = makeBackend(
          const SourceConfig(charger: SourceMode.live), assets,
          setup: setup);
      try {
        backend.start();
        final charger = backend.devices
            .singleWhere((d) => d.role == DashDeviceRole.charger);
        expect(charger.kind, kind.name);
        expect(charger.state, DashDeviceState.unsupported);
        expect(charger.supported, isFalse);
        expect(backend.historySources, isEmpty);
        expect(
            backend.compositionIssues
                .any((m) => m.toLowerCase().contains('charger')),
            isTrue);
        expect(backend.bus.latest(Keys.chargerLink), isNull);
      } finally {
        await backend.dispose();
      }
    }
  });

  test('a BMS-only fixture supplies measured SOC with no controller or Lester',
      () async {
    final setup = CartSetup(
        pack: owner.pack,
        monitor: const MonitorSetup(kind: MonitorKind.bms, pack: 'main'));
    final adapter = PushedPackAdapter(PackRole.bms)
      ..push(PackReading(
          at: kNow,
          source: 'fixture.bms',
          soc: 73,
          voltage: 52,
          socKind: SocKind.measured));
    final b = makeBackend(const SourceConfig(excar: SourceMode.live), assets,
        setup: setup, monitorAdapter: adapter, clock: () => kNow);
    try {
      b.start();
      await waitFor(
          () => b.bus.latest(Keys.batteryDeviceSocPct)?.asDouble == 73);
      expect(b.bus.latest(Keys.batteryDeviceSocPct)?.asDouble, 73);
      expect(b.bus.latest(Keys.batteryDeviceSocPct)?.source, 'fixture.bms');
      await waitFor(() => b.bus.latest(Keys.batterySocPct)?.asDouble == 73);
      expect(b.bus.latest(Keys.batterySocSource)?.value, 'bms');
      expect(b.bus.latest(Keys.batterySocAnchor)?.value, 'measured');
      expect(b.bus.latest(Keys.speedMph), isNull);
      expect(
          b.bus
              .snapshot()
              .keys
              .where((k) => k.startsWith('ctrl.') || k.startsWith('charger.')),
          isEmpty);
      expect(
          b.devices.singleWhere((d) => d.role == DashDeviceRole.monitor).state,
          DashDeviceState.ready);
      adapter.clear();
      await waitFor(() =>
          b.devices
              .singleWhere((d) => d.role == DashDeviceRole.monitor)
              .state ==
          DashDeviceState.disconnected);
      expect(
          b.devices.singleWhere((d) => d.role == DashDeviceRole.monitor).state,
          DashDeviceState.disconnected);
    } finally {
      await b.dispose();
    }
  });

  test('unsupported devices and an unavailable cable leave other roles running',
      () async {
    final setup = owner.copyWith(
        monitor: const MonitorSetup(kind: MonitorKind.shunt, pack: 'main'),
        relayBox: RelayBoxKind.none);
    final b = makeBackend(const SourceConfig(excar: SourceMode.live), assets,
        setup: setup);
    try {
      b.start();
      await waitFor(() => b.bus.latest(Keys.chargerLink)?.value == 'ready');
      expect(b.bus.latest(Keys.speedMph), isNull);
      expect(b.bus.latest(Keys.chargerLink)?.value, 'ready');
      final states = {for (final d in b.devices) d.role: d.state};
      expect(states, {
        DashDeviceRole.controller: DashDeviceState.unsupported,
        DashDeviceRole.monitor: DashDeviceState.unsupported,
        DashDeviceRole.charger: DashDeviceState.ready,
        DashDeviceRole.relay: DashDeviceState.absent
      });
      expect(b.compositionIssues, isNotEmpty);
    } finally {
      await b.dispose();
    }
  });
}
