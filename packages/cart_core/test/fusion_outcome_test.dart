import 'package:cart_core/cart_core.dart';
import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';

/// `battery.charge_outcome` per charge episode, whatever devices see it
/// (Codex review, 2026-12-14).
void main() {
  late VehicleBus bus;
  late BusWriter w;
  late DateTime Function() now;
  late FakeAsync async;

  void begin(FakeAsync a, List<PackAdapter> adapters) {
    async = a;
    now = a.getClock(DateTime(2026, 12, 14, 20)).now;
    bus = VehicleBus();
    w = bus.claimWriter();
    PackFusion(bus: bus, writer: w, adapters: adapters, clock: now).start();
  }

  void step([Duration d = const Duration(seconds: 1)]) => async.elapse(d);
  Object? outcome() => bus.latest(Keys.batteryChargeOutcome)?.value;

  PackReading charger(
          {required ChargePhase phase,
          double amps = 0,
          ChargeOutcome? outcome,
          DateTime? outcomeAt}) =>
      PackReading(
          at: now(),
          source: 'charger.a',
          voltage: 55,
          current: amps,
          charging: amps > 0,
          plugged: true,
          phase: phase,
          outcome: outcome,
          outcomeAt: outcomeAt);

  test('a phase-less BMS starting a charge clears the last outcome', () {
    fakeAsync((a) {
      final c = PushedPackAdapter(PackRole.charger,
          supports: const {PackField.phase, PackField.outcome});
      final bms = PushedPackAdapter(PackRole.bms);
      begin(a, [c, bms]);
      final ended = now();
      c.push(charger(
          phase: ChargePhase.idle,
          outcome: ChargeOutcome.complete,
          outcomeAt: ended));
      step();
      expect(outcome(), 'complete');
      // The charger goes quiet; later a BMS sees a new charge.
      c.clear();
      step(const Duration(minutes: 30));
      for (var i = 0; i < 15; i++) {
        bms.push(PackReading(
            at: now(), source: 'bms.t', voltage: 53, current: 12, soc: 40));
        step();
      }
      expect(bus.latest(Keys.batteryState)?.value, 'charging');
      expect(outcome(), isNull, reason: 'a new charge has no outcome yet');
    });
  });

  test("a newer active phase beats another device's retained outcome", () {
    fakeAsync((a) {
      final old = PushedPackAdapter(PackRole.bms,
          supports: const {PackField.outcome},
          maxAge: const Duration(hours: 1));
      final c = PushedPackAdapter(PackRole.charger,
          supports: const {PackField.phase});
      begin(a, [old, c]);
      final ended = now();
      old.push(PackReading(
          at: now(),
          source: 'bms.t',
          outcome: ChargeOutcome.complete,
          outcomeAt: ended));
      step();
      expect(outcome(), 'complete');
      step(const Duration(minutes: 10));
      c.push(charger(phase: ChargePhase.charging, amps: 15));
      old.push(PackReading(
          at: now(),
          source: 'bms.t',
          outcome: ChargeOutcome.complete,
          outcomeAt: ended));
      step();
      expect(outcome(), isNull);
    });
  });

  test('an old outcome does not come back once a newer charge stops', () {
    fakeAsync((a) {
      final old = PushedPackAdapter(PackRole.bms,
          supports: const {PackField.outcome},
          maxAge: const Duration(hours: 2));
      final b = PushedPackAdapter(PackRole.charger,
          supports: const {PackField.phase});
      begin(a, [old, b]);
      final ended = now();
      void keepOld() => old.push(PackReading(
          at: now(),
          source: 'bms.t',
          outcome: ChargeOutcome.complete,
          outcomeAt: ended));
      keepOld();
      step();
      expect(outcome(), 'complete');
      step(const Duration(minutes: 5));
      for (var i = 0; i < 15; i++) {
        keepOld();
        b.push(charger(phase: ChargePhase.charging, amps: 15));
        step();
      }
      expect(outcome(), isNull);
      // B stops with no outcome of its own; A still reports its old one.
      for (var i = 0; i < 30; i++) {
        keepOld();
        b.push(charger(phase: ChargePhase.idle));
        step();
      }
      expect(bus.latest(Keys.batteryState)?.value, isNot('charging'));
      expect(outcome(), isNull, reason: "B's end is unknown, not A's complete");
    });
  });

  test('the end of a charge is not undone by the state lagging behind', () {
    fakeAsync((a) {
      final c = PushedPackAdapter(PackRole.charger,
          supports: const {PackField.phase, PackField.outcome});
      begin(a, [c]);
      for (var i = 0; i < 15; i++) {
        c.push(charger(phase: ChargePhase.topping, amps: 6));
        step();
      }
      expect(bus.latest(Keys.batteryState)?.value, 'charging');
      final ended = now();
      c.push(charger(
          phase: ChargePhase.idle,
          outcome: ChargeOutcome.complete,
          outcomeAt: ended));
      step();
      expect(outcome(), 'complete');
      expect(bus.latest(Keys.batteryChargeOutcome)!.timestamp, ended);
    });
  });

  test('an old current reading is not counted as charge', () {
    fakeAsync((a) {
      final c = PushedPackAdapter(PackRole.charger);
      begin(a, [c]);
      final start = now();
      for (var i = 0; i < 20; i++) {
        c.push(PackReading(
            at: now(),
            source: 'charger.a',
            voltage: 55,
            current: 20,
            charging: true,
            plugged: true));
        step();
      }
      final ah = bus.latest(Keys.batteryChargeAh)!.asDouble!;
      // Voltage keeps coming; the current reading stops at its last time.
      final ampsAt = now();
      for (var i = 0; i < 30; i++) {
        c.push(PackReading(
            at: now(),
            source: 'charger.a',
            voltage: 55,
            current: 20,
            charging: true,
            plugged: true,
            fieldAt: {PackField.current: ampsAt}));
        step();
      }
      final more = bus.latest(Keys.batteryChargeAh)!.asDouble! - ah;
      expect(more, lessThan(20 * 6 / 3600 + .001),
          reason: 'at most maxStep (5 s) of a stale current; '
              '${now().difference(start)}');
    });
  });
}
