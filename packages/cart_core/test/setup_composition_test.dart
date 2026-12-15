import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cart_core/cart_core.dart';
import 'package:cart_core/io.dart';
import 'package:cart_setup/cart_setup.dart';
import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  late CartAssets assets;
  late CartSetup owner;
  late CartInputs inputs;
  setUpAll(() async {
    final files = await bundledAssetSources();
    final text = {
      for (final e in files.entries) e.key: File(e.value).readAsStringSync()
    };
    assets = await CartAssets.fromReader((path) async => text[path]!);
    final profile = jsonDecode(
        File('../cart_setup/test/fixtures/legacy_profile_2026-12-15.json')
            .readAsStringSync()) as Map<String, dynamic>;
    owner = setupFromLegacy(
            profile, const LegacySettings(relayMode: 'off', relayBound: true))
        .setup;
    inputs = CartInputs.fromProfile(
        name: profile['name'] as String,
        controller: profile['controller'],
        inputs: profile['inputs']);
  });

  test('legacy owner setup preserves the simulated bus snapshot', () {
    final observedAt = DateTime.utc(2026, 12, 15, 12);
    Map<String, Object?> snapshot(CartSetup? setup) {
      return fakeAsync((async) {
        final core = CartCore.create(
            setup: setup,
            config: const SourceConfig(),
            assets: assets,
            pack: const PackModel(),
            cartInputs: inputs,
            clock: () => observedAt,
            simElapsed: () => const Duration(seconds: 5));
        core.start();
        // Let every source poll. CPU scheduling may change the number of
        // polls; each sample describes the same fixed snapshot instant.
        async.elapse(const Duration(seconds: 6));
        final result = {
          for (final e in core.bus.snapshot().entries)
            e.key: [
              e.value.value,
              e.value.unit,
              e.value.quality.name,
              e.value.source,
              e.value.timestamp.toIso8601String()
            ]
        };
        expect(result, contains(Keys.speedMph));
        expect(result, contains(Keys.chargerStage));
        unawaited(core.stop());
        async.elapse(const Duration(seconds: 5));
        return result;
      });
    }

    expect(snapshot(owner), snapshot(null));
  });

  test('no charger or relay opens no transports or publishes their keys', () {
    final setup = owner.copyWith(
        charger: const ChargerSetup.none(), relayBox: RelayBoxKind.none);
    for (final mode in [SourceMode.live, SourceMode.sim]) {
      var opened = 0;
      final core = CartCore.create(
          setup: setup,
          assets: assets,
          config: SourceConfig(charger: mode, relay: RelayMode.live),
          liveChargerTransport: () {
            opened++;
            throw StateError('absent');
          },
          meshConnector: MeshConnector(() {
            opened++;
            throw StateError('absent');
          }));
      expect(core.controllerActive, isTrue);
      expect(core.chargerActive, isFalse);
      expect(core.relayActive, isFalse);
      expect(core.historySources, isEmpty);
      fakeAsync((a) {
        core.start();
        a.elapse(const Duration(seconds: 2));
        for (final c in ChargerCommand.values) {
          expect(
              core.chargerCommands.blockedReason(c), 'No charger on this cart');
        }
        expect(core.relayStatus.link, 'off');
        expect(core.accessoryCommands.allLightsOffBlocked, isNotNull);
        expect(core.meshMessages.sendBlockedReason, isNotNull);
        expect(
            core.bus.snapshot().keys.where((k) => [
                  'charger.',
                  'relay.',
                  'mesh.',
                  'accessory.'
                ].any(k.startsWith)),
            isEmpty);
        unawaited(core.stop());
        a.elapse(const Duration(seconds: 3));
      });
      expect(opened, 0);
    }
  });

  test('a failed charger factory keeps the controller and its speed running',
      () {
    final core = CartCore.create(
        setup: owner,
        assets: assets,
        config: const SourceConfig(charger: SourceMode.live),
        simElapsed: () => const Duration(seconds: 5),
        liveChargerTransport: () => throw StateError('BLE unavailable'));
    fakeAsync((a) {
      core.start();
      a.elapse(const Duration(seconds: 3));
      expect(core.bus.number(Keys.speedMph), greaterThan(0));
      expect(core.compositionIssues.single, contains('BLE unavailable'));
      expect(core.historySources, isEmpty);
      expect(
          core.chargerCommands.blockedReason(ChargerCommand.start), isNotNull);
      unawaited(core.stop());
      a.elapse(const Duration(seconds: 2));
    });
  });

  test(
      'a live BMS alone supplies measured pack data with no simulated controller',
      () {
    final adapter = PushedPackAdapter(PackRole.bms);
    final setup = CartSetup(
        pack: owner.pack.copyWith(chemistry: Chemistry.unknown),
        monitor: const MonitorSetup(kind: MonitorKind.bms, pack: 'main'),
        charger:
            const ChargerSetup(kind: ChargerKind.bmsManaged, pack: 'main'));
    fakeAsync((a) {
      final now = a.getClock(DateTime.utc(2026, 12, 15)).now;
      final core = CartCore.create(
          setup: setup,
          assets: assets,
          config: const SourceConfig(),
          monitorAdapter: adapter,
          clock: now);
      adapter.push(PackReading(
          at: now(),
          source: 'bms.test',
          voltage: 52,
          current: -8,
          soc: 82,
          socKind: SocKind.measured));
      core.start();
      a.elapse(const Duration(seconds: 2));
      expect(core.monitorActive, isTrue);
      expect(core.monitorReady, isTrue);
      expect(core.controllerActive, isFalse);
      expect(core.bus.number(Keys.batterySocPct), 82);
      expect(core.bus.latest(Keys.batterySocPct)!.quality, SignalQuality.live);
      expect(core.bus.latest(Keys.batteryCurrent)!.source, 'bms.test');
      expect(
          core.bus.snapshot().keys.where((k) =>
              k.startsWith('ctrl.') ||
              k.startsWith('charger.') ||
              k.startsWith('drive.')),
          isEmpty);
      expect(core.bus.latest(Keys.gpsLat), isNull);
      expect(core.bus.latest(Keys.bodyLights), isNull);
      expect(core.historySources, isEmpty);
      unawaited(core.stop());
      a.elapse(const Duration(seconds: 1));
    });
  });

  test('a shunt without charger phases reaches full by measured taper', () {
    final shunt = PushedPackAdapter(PackRole.shunt);
    final setup = CartSetup(
        pack: owner.pack,
        monitor: const MonitorSetup(kind: MonitorKind.shunt, pack: 'main'),
        charger: const ChargerSetup(kind: ChargerKind.external, pack: 'main'));
    fakeAsync((a) {
      final now = a.getClock(DateTime.utc(2026, 12, 15)).now;
      final core = CartCore.create(
          setup: setup,
          assets: assets,
          config: const SourceConfig(),
          monitorAdapter: shunt,
          clock: now);
      core.start();
      for (var i = 0; i < 390; i++) {
        shunt.push(PackReading(
            at: now(),
            source: 'shunt.test',
            voltage: i < 60 ? 56 : 58.2,
            current: i < 60 ? 20 : 4,
            soc: i == 0 ? 62 : null,
            socKind: SocKind.estimated));
        a.elapse(const Duration(seconds: 1));
      }
      expect(core.bus.number(Keys.batterySocPct), 100);
      expect(core.bus.text(Keys.batterySocAnchor), 'full');
      unawaited(core.stop());
      a.elapse(const Duration(seconds: 1));
    });
  });
}
