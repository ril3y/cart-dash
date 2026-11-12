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

    /// A real hold: begin, let [hold] pass on the issuer's clock, release.
    ConfirmedIntent held(ChargerCommandGate g, ChargerCommand c) {
      final t = g.issuer.beginHold(c);
      clock.advance(hold);
      return g.issuer.release(t);
    }

    test('hold-to-confirm: the issuer measures the hold itself', () {
      final g = gate();
      expect(IntentIssuer.minHold, const Duration(milliseconds: 1500));
      final t = g.issuer.beginHold(ChargerCommand.start);
      clock.advance(const Duration(milliseconds: 1499));
      expect(() => g.issuer.release(t), throwsA(isA<IntentRejected>()));
      // The token is spent even when rejected: no second try on it.
      clock.advance(const Duration(seconds: 1));
      expect(() => g.issuer.release(t), throwsA(isA<IntentRejected>()));
      expect(t.released, isTrue);

      final ok = g.issuer.beginHold(ChargerCommand.stop);
      clock.advance(IntentIssuer.minHold);
      final i = g.issuer.release(ok);
      expect(i.command, ChargerCommand.stop);
    });

    test(
        'hold-to-confirm: no hold, a foreign token or an abandoned hold '
        'mints nothing', () {
      final a = gate(), b = gate();
      // Released immediately: 0 ms on the issuer's clock.
      expect(() => a.issuer.release(a.issuer.beginHold(ChargerCommand.start)),
          throwsA(isA<IntentRejected>()));
      final t = a.issuer.beginHold(ChargerCommand.start);
      clock.advance(hold);
      expect(() => b.issuer.release(t), throwsA(isA<IntentRejected>()));
      final old = a.issuer.beginHold(ChargerCommand.start);
      clock.advance(IntentIssuer.maxHold + const Duration(seconds: 1));
      expect(() => a.issuer.release(old), throwsA(isA<IntentRejected>()));
    });

    test('sim mode: start / stop are logged only', () async {
      final g = gate();
      for (final c in ChargerCommand.values) {
        expect(g.blockedReason(c), isNull);
        final e = await g.execute(held(g, c));
        expect(e.command, c);
        expect(e.mode, SourceMode.sim);
        expect(e.note, contains('logged only'));
        expect(e.outcome, CommandOutcome.logged);
      }
      expect(g.log.map((e) => e.command), ChargerCommand.values);
      expect(ChargerCommand.values.map((c) => c.name), ['start', 'stop'],
          reason: 'no other charger command exists (no Equalize: the '
              'charger decides that from its profile)');
    });

    test('an intent is single-use', () async {
      final g = gate();
      final i = held(g, ChargerCommand.stop);
      await g.execute(i);
      expect(i.spent, isTrue);
      expect(() => g.execute(i), throwsA(isA<IntentRejected>()));
      expect(g.log, hasLength(1));
    });

    test('an intent expires after 10 s', () async {
      final g = gate();
      final i = held(g, ChargerCommand.start);
      clock.advance(const Duration(seconds: 11));
      expect(() => g.execute(i), throwsA(isA<IntentRejected>()));
      expect(g.log, isEmpty);
    });

    test('an intent from another gate is refused', () async {
      final a = gate(), b = gate();
      final i = held(a, ChargerCommand.start);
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
          g.execute(held(g, ChargerCommand.start)),
          throwsA(isA<IntentRejected>()
              .having((e) => e.reason, 'reason', 'cart is moving')));
      writer.markStale(namespace: Namespace.drive);
      expect(g.blockedReason(ChargerCommand.start), 'cart is moving');
      // Reverse (negative speed) is moving too.
      writer.put(Keys.speedMph, -3.0,
          quality: SignalQuality.sim, source: 't', at: clock.now());
      expect(g.blockedReason(ChargerCommand.start), 'cart is moving');
      writer.put(Keys.speedMph, 0.0,
          quality: SignalQuality.sim, source: 't', at: clock.now());
      expect(g.blockedReason(ChargerCommand.start), isNull);
      expect(g.log, isEmpty);
    });

    test('refused while the charger is released to the phone', () async {
      final g = gate();
      released = true;
      expect(g.blockedReason(ChargerCommand.stop),
          'charger released to the phone');
      expect(() => g.execute(held(g, ChargerCommand.stop)),
          throwsA(isA<IntentRejected>()));
    });

    test('bridge / replay never send; live without a link is not ready',
        () async {
      for (final m in [SourceMode.bridge, SourceMode.replay]) {
        final g = gate(m);
        expect(g.blockedReason(ChargerCommand.start),
            'charger commands need the live charger');
        await expectLater(g.execute(held(g, ChargerCommand.start)),
            throwsA(isA<IntentRejected>()));
        expect(g.log, isEmpty);
      }
      final live = ChargerCommandGate(
          mode: SourceMode.live,
          bus: bus,
          chargerReleased: () => released,
          noticeAccepted: () => true,
          clock: clock.now);
      expect(
          live.blockedReason(ChargerCommand.start), 'charger link not ready');
      // Without noticeAccepted the default is "not accepted".
      expect(gate(SourceMode.live).blockedReason(ChargerCommand.start),
          ChargerCommandGate.noticeReason);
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
