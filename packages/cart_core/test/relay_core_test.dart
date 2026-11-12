// The relay box inside CartCore (relay off / sim), plus the accessory map,
// binding and motion rule on their own.
import 'package:cart_core/cart_core.dart';
import 'package:cart_core/io.dart';
import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  late CartAssets assets;
  setUpAll(() async => assets = await loadPackageAssets());

  test(
      'relay=sim: the default map; the headlights stay the ILL input '
      '(the sim toggle), never a relay', () async {
    final core = CartCore.create(
        config: const SourceConfig(relay: RelayMode.sim), assets: assets);
    core.start();
    final bus = core.bus;
    expect(core.simLights, isNotNull,
        reason: 'body.lights is the ILL input (here its simulator)');
    await waitFor(() => bus.text(Keys.relayLink) == 'ready',
        timeout: const Duration(seconds: 10), what: 'relay ready');
    expect(bus.latest(Keys.relayLink)!.quality, SignalQuality.sim);
    expect(core.relayStatus.mode, 'sim');
    expect(core.relayStatus.binding?.nodeId, core.relayStatus.boxNodeId);
    await waitFor(() => bus.value(Keys.accessory('light.running')) == true,
        what: 'running lights on through NC');
    final port = core.accessoryCommands;
    expect(port.accessories.map((a) => a.id), ['light.running', 'light.rope']);
    final r = await port.set('light.rope', on: true);
    expect(r.ok, isTrue, reason: '$r');
    expect(bus.value(Keys.accessory('light.rope')), isTrue);
    core.simLights!.set(true);
    expect(bus.value(Keys.bodyLights), isTrue);
    expect(bus.latest(Keys.bodyLights)!.source, isNot('relay'));
    expect(bus.text(Keys.meshLink), 'ready');
    expect(core.meshMessages.sendBlockedReason, isNull);
    await core.stop();
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('relay=off: link off, ports refuse, the sim lights toggle stays',
      () async {
    final core = CartCore.create(config: const SourceConfig(), assets: assets);
    core.start();
    expect(core.bus.text(Keys.relayLink), 'off');
    expect(core.bus.text(Keys.relayTransport), 'none');
    expect(core.bus.text(Keys.meshLink), 'off');
    expect(core.simLights, isNotNull);
    final r = await core.accessoryCommands.set('light.rope', on: true);
    expect(r.outcome, AccessoryOutcome.refused);
    expect(r.message, contains('No relay box'));
    expect(() => core.meshMessages.send(kEveryone, 'hi'),
        throwsA(isA<MeshSendBlocked>()));
    await core.stop();
  });

  test('relay=live needs a MeshConnector', () {
    expect(
        () => CartCore.create(
            config: const SourceConfig(relay: RelayMode.live), assets: assets),
        throwsArgumentError);
  });

  test('RELAY_SOURCE from the environment', () {
    expect(SourceConfig.fromEnvironment({'RELAY_SOURCE': 'sim'}).relay,
        RelayMode.sim);
    expect(SourceConfig.fromEnvironment({}).relay, RelayMode.off);
    expect(() => SourceConfig.fromEnvironment({'RELAY_SOURCE': 'bluetooth'}),
        throwsFormatException);
    expect(const SourceConfig().copyWith(relay: RelayMode.live).relay,
        RelayMode.live);
  });

  group('AccessoryMap', () {
    test(
        'defaults: running lights (inverted) and rope on CH1/CH2, nothing '
        'sensed', () {
      final m = AccessoryMap.defaults;
      expect(m.accessories.map((a) => a.id), ['light.running', 'light.rope']);
      expect(m.roles, ['RELAY_1', 'RELAY_2']);
      expect(m['light.running']!.activeLow, isTrue, reason: 'NC, fail-on');
      expect(m['light.rope']!.activeLow, isFalse);
      expect(m.accessories.where((a) => a.provider is SensedInput), isEmpty);
      expect(m.accessories.map((a) => a.restore),
          everyElement(RestorePolicy.never));
      expect(AccessoryMap.fromJson(m.toJson()).toJson(), m.toJson());
    });

    test('a saved map with a sensed low beam still reads; withoutSensed', () {
      final saved = AccessoryMap([
        ...AccessoryMap.defaults.accessories,
        AccessoryCatalog.config('light.low_beam', const SensedInput('ill')),
      ]);
      final m = AccessoryMap.fromJson(saved.toJson());
      expect(m['light.low_beam']!.provider, const SensedInput('ill'));
      expect(m.withoutSensed().accessories.map((a) => a.id),
          ['light.running', 'light.rope']);
    });

    test('catalog: every function has defaults; beams lock while moving', () {
      for (final id in Keys.accessoryIds) {
        final a = AccessoryCatalog.config(id, const RelayChannel('RELAY_1'));
        expect(a.id, id);
        expect(a.label, isNot(id), reason: 'a real label for $id');
      }
      for (final id in ['light.low_beam', 'light.high_beam']) {
        final a = AccessoryCatalog.config(id, const RelayChannel('RELAY_1'));
        expect(a.lockWhileMoving, isTrue);
        expect(a.tier, AccessoryTier.comfort, reason: 'on is one tap');
        expect(a.showOnHome, isFalse);
      }
      expect(
          AccessoryCatalog.config('light.rope', const RelayChannel('RELAY_5'))
              .showOnHome,
          isTrue);
      expect(
          () => AccessoryCatalog.config(
              'light.disco', const RelayChannel('RELAY_1')),
          throwsArgumentError);
    });

    test('JSON round trip, strict on the way in', () {
      final j = AccessoryMap.defaults.toJson();
      final back = AccessoryMap.fromJson(j);
      expect(back.toJson(), j);
      expect(
          () => AccessoryMap.fromJson([
                {
                  'id': 'light.disco',
                  'label': 'x',
                  'provider': {'type': 'relay', 'role': 'RELAY_1'}
                }
              ]),
          throwsFormatException);
      expect(
          () => AccessoryMap.fromJson([
                {
                  'id': 'horn',
                  'label': 'Horn',
                  'maxOnMs': 60000,
                  'provider': {'type': 'relay', 'role': 'RELAY_4'}
                }
              ]),
          throwsFormatException);
      expect(
          () => AccessoryMap([
                const AccessoryConfig(
                    id: 'light.overhead',
                    label: 'a',
                    provider: RelayChannel('RELAY_1')),
                const AccessoryConfig(
                    id: 'aux.2', label: 'b', provider: RelayChannel('RELAY_1')),
              ]),
          throwsArgumentError);
    });
  });

  test('BoxBinding compares the whole key; shows 8 hex', () {
    final b = BoxBinding(nodeId: 'ac276ebc33d40001', publicKey: 'ab' * 32);
    expect(b.nodeId, 'AC276EBC33D40001');
    expect(b.fingerprint, 'ABABABAB');
    expect(b.matches('AC276EBC33D40001', 'AB' * 32), isTrue);
    expect(b.matches('AC276EBC33D40001', '${'AB' * 31}AC'), isFalse);
    expect(BoxBinding.fromJson(b.toJson()), b);
    expect(BoxBinding.fromJson({'nodeId': 'xyz', 'publicKey': 'ab'}), isNull);
  });

  test('MotionRule: above 2 mph for 2 s; unknown speed is moving', () {
    fakeAsync((fa) {
      final bus = VehicleBus();
      final w = bus.claimWriter();
      final now = fa.getClock(DateTime(2026, 10, 27)).now;
      var override = false;
      final m = MotionRule(bus, clock: now, unknownIsParked: () => override)
        ..start();
      expect(m.moving, isTrue, reason: 'no speed source');
      override = true;
      expect(m.moving, isFalse);
      void speed(double v) => w.put(Keys.speedMph, v,
          quality: SignalQuality.live, source: 't', at: now());
      speed(5);
      fa.elapse(const Duration(milliseconds: 500));
      expect(m.moving, isFalse, reason: 'not yet 2 s');
      fa.elapse(const Duration(milliseconds: 600));
      speed(5);
      fa.elapse(const Duration(seconds: 1));
      speed(5);
      expect(m.moving, isTrue);
      speed(1);
      fa.elapse(const Duration(milliseconds: 200));
      expect(m.moving, isFalse);
      m.stop();
      fa.flushTimers(flushPeriodicTimers: false);
    });
  });

  group('MotionRule: definitely parked with no speed', () {
    late VehicleBus bus;
    late BusWriter w;
    late MotionRule m;
    final at = DateTime(2026, 10, 30);
    void put(String k, Object? v, {bool stale = false}) => w.put(k, v,
        quality: stale ? SignalQuality.stale : SignalQuality.live,
        source: 't',
        at: at);
    setUp(() {
      bus = VehicleBus();
      w = bus.claimWriter();
      m = MotionRule(bus, clock: () => at);
    });

    test('controller link off (key off / ACC): parked', () {
      put(Keys.ctrlLink, 'off');
      expect(m.moving, isFalse);
      expect(m.blockedReason, isNull);
    });

    test('parking brake on: parked; off or stale: still moving', () {
      put(Keys.ctrlLink, 'connected');
      put(Keys.parkBrake, true);
      expect(m.moving, isFalse);
      put(Keys.parkBrake, false);
      expect(m.moving, isTrue);
      put(Keys.parkBrake, true, stale: true);
      expect(m.moving, isTrue, reason: 'a stale brake proves nothing');
    });

    test('unknown speed with the link connected, lost or absent: moving', () {
      expect(m.moving, isTrue, reason: 'no controller at all');
      expect(m.blockedReason, 'Only while stopped: no speed reading');
      for (final link in ['connected', 'lost', 'connecting', 'none']) {
        put(Keys.ctrlLink, link);
        expect(m.moving, isTrue, reason: link);
      }
    });

    test('a fresh speed always decides: not less safe while moving', () {
      fakeAsync((fa) {
        final now = fa.getClock(at).now;
        final bus = VehicleBus();
        final w = bus.claimWriter();
        final m = MotionRule(bus, clock: now)..start();
        void put(String k, Object? v) =>
            w.put(k, v, quality: SignalQuality.live, source: 't', at: now());
        // The brake reads on and the controller link says off, but the GPS
        // says 12 mph: moving.
        put(Keys.parkBrake, true);
        put(Keys.ctrlLink, 'off');
        put(Keys.gpsSpeedMph, 12.0);
        fa.elapse(const Duration(seconds: 3));
        put(Keys.gpsSpeedMph, 12.0);
        expect(m.moving, isTrue);
        expect(m.blockedReason, 'Only while stopped');
        put(Keys.gpsSpeedMph, 0.5);
        expect(m.moving, isFalse);
        m.stop();
        fa.flushTimers(flushPeriodicTimers: false);
      });
    });
  });
}
