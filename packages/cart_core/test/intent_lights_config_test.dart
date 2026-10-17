import 'package:cart_core/cart_core.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  group('ConfirmedIntent / ChargerCommandGate', () {
    late FakeClock clock;
    late VehicleBus bus;
    late BusWriter writer;
    var released = false;

    ChargerCommandGate gate([SourceMode mode = SourceMode.sim]) =>
        ChargerCommandGate(
            mode: mode,
            bus: bus,
            chargerReleased: () => released,
            clock: clock.now);

    setUp(() {
      clock = FakeClock();
      bus = VehicleBus();
      writer = bus.claimWriter();
      released = false;
    });

    const hold = Duration(seconds: 2);

    test('hold-to-confirm: too short a hold mints nothing', () {
      final g = gate();
      expect(
          () => g.issuer.confirm(ChargerCommand.start,
              heldFor: const Duration(milliseconds: 1499)),
          throwsA(isA<IntentRejected>()));
      expect(IntentIssuer.minHold, const Duration(milliseconds: 1500));
    });

    test('sim mode: start / stop / equalize are logged only', () async {
      final g = gate();
      for (final c in ChargerCommand.values) {
        expect(g.blockedReason(c), isNull);
        final e = await g.execute(g.issuer.confirm(c, heldFor: hold));
        expect(e.command, c);
        expect(e.mode, SourceMode.sim);
        expect(e.note, contains('logged only'));
      }
      expect(g.log.map((e) => e.command), ChargerCommand.values);
      expect(ChargerCommand.values.map((c) => c.name),
          ['start', 'stop', 'equalize'],
          reason: 'no other charger command exists');
    });

    test('an intent is single-use', () async {
      final g = gate();
      final i = g.issuer.confirm(ChargerCommand.stop, heldFor: hold);
      await g.execute(i);
      expect(i.spent, isTrue);
      expect(() => g.execute(i), throwsA(isA<IntentRejected>()));
      expect(g.log, hasLength(1));
    });

    test('an intent expires after 10 s', () async {
      final g = gate();
      final i = g.issuer.confirm(ChargerCommand.start, heldFor: hold);
      clock.advance(const Duration(seconds: 11));
      expect(() => g.execute(i), throwsA(isA<IntentRejected>()));
      expect(g.log, isEmpty);
    });

    test('an intent from another gate is refused', () async {
      final a = gate(), b = gate();
      final i = a.issuer.confirm(ChargerCommand.start, heldFor: hold);
      expect(() => b.execute(i), throwsA(isA<IntentRejected>()));
      expect(i.spent, isFalse, reason: 'still usable at its own gate');
      await a.execute(i);
    });

    test('refused while the cart moves (even a stale last-known speed)',
        () async {
      final g = gate();
      writer.put(Keys.speedMph, 3.0,
          quality: SignalQuality.sim, source: 't', at: clock.now());
      expect(g.blockedReason(ChargerCommand.start), 'cart is moving');
      await expectLater(
          g.execute(g.issuer.confirm(ChargerCommand.start, heldFor: hold)),
          throwsA(isA<IntentRejected>()
              .having((e) => e.reason, 'reason', 'cart is moving')));
      writer.markStale(namespace: Namespace.drive);
      expect(g.blockedReason(ChargerCommand.start), 'cart is moving');
      writer.put(Keys.speedMph, 0.0,
          quality: SignalQuality.sim, source: 't', at: clock.now());
      expect(g.blockedReason(ChargerCommand.start), isNull);
      expect(g.log, isEmpty);
    });

    test('refused while the charger is released to the phone', () async {
      final g = gate();
      released = true;
      expect(g.blockedReason(ChargerCommand.equalize),
          'charger released to the phone');
      expect(
          () => g.execute(
              g.issuer.confirm(ChargerCommand.equalize, heldFor: hold)),
          throwsA(isA<IntentRejected>()));
    });

    test('non-sim modes are not enabled in M0', () async {
      for (final m in [SourceMode.live, SourceMode.bridge, SourceMode.replay]) {
        final g = gate(m);
        expect(g.blockedReason(ChargerCommand.start), isNotNull);
        expect(
            () => g
                .execute(g.issuer.confirm(ChargerCommand.start, heldFor: hold)),
            throwsUnsupportedError);
        expect(g.log, isEmpty);
      }
    });
  });

  group('body.lights', () {
    test('sim toggle publishes body.lights', () async {
      final bus = VehicleBus();
      final toggle = SimLightsToggle();
      final src = BodyLightsSource(toggle, bus.claimWriter());
      src.start();
      expect(bus.value(Keys.bodyLights), isFalse);
      toggle.toggle();
      expect(bus.value(Keys.bodyLights), isTrue);
      expect(bus.latest(Keys.bodyLights)!.quality, SignalQuality.sim);
      expect(bus.latest(Keys.bodyLights)!.source, 'body.sim');
      toggle.set(false);
      expect(bus.value(Keys.bodyLights), isFalse);
      await src.stop();
      toggle.set(true);
      expect(bus.value(Keys.bodyLights), isFalse, reason: 'stopped');
      await toggle.dispose();
    });
  });

  group('ClockSyncPolicy', () {
    final t = DateTime.utc(2026, 10, 17, 8);
    test('at most once per day by default', () {
      const p = ClockSyncPolicy.oncePerDay;
      expect(p.due(null, t), isTrue);
      expect(p.due(t, t.add(const Duration(hours: 23))), isFalse);
      expect(p.due(t, t.add(const Duration(hours: 24))), isTrue);
      expect(ClockSyncPolicy.never.due(null, t), isFalse);
      expect(ClockSyncPolicy.everyConnect.due(t, t), isTrue);
    });
  });

  group('SourceConfig', () {
    test('defaults: sim everywhere, drive scenario, bridge on 5331', () {
      final c = SourceConfig.fromEnvironment(const {});
      expect((c.charger, c.excar, c.scenario),
          (SourceMode.sim, SourceMode.sim, SimScenario.drive));
      expect((c.bridgeHost, c.bridgePort), ('127.0.0.1', 5331));
    });

    test('per-bus modes from dart-defines', () {
      final c = SourceConfig.fromEnvironment(const {
        'CHARGER_SOURCE': 'live',
        'EXCAR_SOURCE': 'tcp',
        'SIM_SCENARIO': 'charging',
        'EXCAR_BRIDGE': '10.0.2.2:5332',
      });
      expect(c.charger, SourceMode.live);
      expect(c.excar, SourceMode.bridge);
      expect(c.scenario, SimScenario.charging);
      expect((c.bridgeHost, c.bridgePort), ('10.0.2.2', 5332));
      expect(
          SourceConfig.fromEnvironment(const {'EXCAR_SOURCE': ' Replay '})
              .excar,
          SourceMode.replay);
    });

    test('bad values fail loudly', () {
      expect(() => SourceConfig.fromEnvironment(const {'EXCAR_SOURCE': 'usb'}),
          throwsFormatException);
      expect(() => SourceConfig.fromEnvironment(const {'EXCAR_BRIDGE': 'h:x'}),
          throwsFormatException);
      expect(() => SimScenario.parse('race'), throwsFormatException);
    });

    test('quality per mode', () {
      expect(SourceMode.sim.quality, SignalQuality.sim);
      expect(SourceMode.replay.quality, SignalQuality.replay);
      expect(SourceMode.bridge.quality, SignalQuality.live);
      expect(SourceMode.live.quality, SignalQuality.live);
    });
  });
}
