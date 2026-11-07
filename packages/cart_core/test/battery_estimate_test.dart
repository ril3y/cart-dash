import 'dart:async';

import 'package:cart_core/cart_core.dart';
import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';

import 'helpers.dart';

class MemoryStore implements BatteryEstimateStore {
  MemoryStore([this.state]);
  Map<String, Object?>? state;
  int saves = 0;
  @override
  Future<Map<String, Object?>?> read() async => state;
  @override
  Future<void> write(Map<String, Object?> s) async {
    state = s;
    saves++;
  }
}

/// The owner's pack: 220 Ah flooded, half usable, so 1 % = 1.1 Ah.
const owner = PackModel();

void main() {
  late FakeAsync async;
  late DateTime Function() now;
  late VehicleBus bus;
  late BusWriter writer;
  late BatteryEstimator est;

  void put(String key, Object? v) =>
      writer.put(key, v, quality: SignalQuality.live, source: 't', at: now());

  /// Starts an estimator over a fresh bus at 2026-10-27 08:00.
  void begin(FakeAsync a,
      {MemoryStore? store, PackModel pack = owner, PackAdapter? device}) {
    async = a;
    now = a.getClock(DateTime(2026, 10, 27, 8)).now;
    bus = VehicleBus();
    writer = bus.claimWriter();
    // The devices' keys reach the estimate through the pack model, as on
    // the cart.
    PackFusion(
            bus: bus,
            writer: writer,
            adapters: [
              if (device != null) device,
              const ChargerPackAdapter(),
              ControllerPackAdapter()
            ],
            clock: now)
        .start();
    est = BatteryEstimator(
        bus: bus, writer: writer, pack: pack, store: store, clock: now);
    unawaited(est.start());
    a.flushMicrotasks();
  }

  void step([Duration d = const Duration(milliseconds: 500)]) =>
      async.elapse(d);

  /// [amps] every half second for [seconds].
  void drive(double amps, int seconds) {
    for (var i = 0; i < seconds * 2; i++) {
      put(Keys.packCurrent, amps);
      step();
    }
  }

  /// A charger plugged in and charging at [amps], held long enough for
  /// the pack model to call it a charge. Returns the estimate then.
  double? startCharge({double ah = 0, double amps = 20}) {
    put(Keys.chargerAcPresent, true);
    put(Keys.chargerCharging, true);
    put(Keys.chargerAmps, amps);
    put(Keys.chargerAmpHours, ah);
    step(const Duration(seconds: 11));
    expect(bus.value(Keys.batteryState), 'charging');
    return est.soc;
  }

  /// The estimate itself (the bus has it rounded, every 5 s).
  double? soc() => est.soc;

  /// The controller's BDI, taken once the charger has had its 30 s.
  void seedBdi(double pct) {
    put(Keys.packSocPct, pct);
    step(const Duration(seconds: 30));
  }

  test('nothing published until a seed; the controller SOC seeds it last', () {
    fakeAsync((a) {
      begin(a);
      step(const Duration(seconds: 6));
      expect(soc(), isNull);
      expect(bus.latest(Keys.batterySocPct), isNull);
      put(Keys.packSocPct, 80);
      step();
      expect(soc(), isNull, reason: 'the charger gets 30 s to speak first');
      step(const Duration(seconds: 30));
      expect(bus.number(Keys.batterySocPct), 80);
      expect(bus.value(Keys.batterySocSource), 'estimate');
      expect(bus.value(Keys.batterySocAnchor), 'controller');
      expect(bus.number(Keys.batteryAhSinceFull), closeTo(22, .01));
      // A later controller value does not move the estimate.
      put(Keys.packSocPct, 40);
      step();
      expect(soc(), 80);
    });
  });

  test('counts draw and regen; a gap is not counted', () {
    fakeAsync((a) {
      begin(a);
      seedBdi(80);
      // 66 A for a minute = 1.1 Ah = 1 %.
      drive(66, 60);
      expect(soc(), closeTo(79, .1));
      // Regen puts some back (moving: regen is never a charge).
      put(Keys.speedMph, 12.0);
      drive(-33, 60);
      expect(soc(), closeTo(79.5, .1));
      // The reading goes quiet (link lost, key off): the last current
      // is counted for at most 5 s more (33 A x 5 s = 0.04 %), not on and
      // on.
      final before = est.soc!;
      step(const Duration(seconds: 30));
      expect(est.soc! - before, inInclusiveRange(0, .05));
    });
  });

  test('the inverted-current flag is not applied again (the source did)', () {
    fakeAsync((a) {
      begin(a, pack: const PackModel(invertCurrent: true));
      seedBdi(50);
      drive(66, 60);
      expect(soc(), closeTo(49, .1));
    });
  });

  test('charging adds the charger Ah times the efficiency, 99 % until done',
      () {
    fakeAsync((a) {
      begin(a);
      seedBdi(50);
      final s0 = startCharge()!;
      put(Keys.chargerAmpHours, 11.0);
      step();
      // 11 Ah x 0.85 = 9.35 Ah = 8.5 %.
      expect(soc(), closeTo(s0 + 8.5, .05));
      // The controller's own idle draw is not counted while charging.
      drive(5, 30);
      expect(soc(), closeTo(s0 + 8.5, .05));
      put(Keys.chargerAmpHours, 90.0);
      step();
      expect(soc(), 99);
      put(Keys.chargerStage, 'finish');
      step();
      expect(soc(), 99, reason: 'finish is still charging on the Lester');
      put(Keys.chargerStage, 'equalize');
      step();
      expect(soc(), 100);
      expect(bus.value(Keys.batterySocAnchor), 'full');
      expect(bus.number(Keys.batteryAhSinceFull), 0);
    });
  });

  test("the charger's own 100 % while plugged in is full", () {
    fakeAsync((a) {
      begin(a);
      put(Keys.packSocPct, 70);
      put(Keys.chargerAcPresent, true);
      put(Keys.chargerSocPct, 100);
      step();
      expect(soc(), 100);
      expect(bus.value(Keys.batterySocAnchor), 'full');
    });
  });

  test('a new charge (the counter drops) counts from zero', () {
    fakeAsync((a) {
      begin(a);
      seedBdi(40);
      final s0 = startCharge(ah: 30)!;
      expect(s0, closeTo(40, .1), reason: 'the first reading is the baseline');
      put(Keys.chargerAmpHours, 2.2);
      step();
      expect(soc(), closeTo(s0 + 2.2 * .85 / 1.1, .05));
    });
  });

  group('no device names', () {
    test('a measured SOC is passed through, 100 is full', () {
      fakeAsync((a) {
        final bms = PushedPackAdapter(PackRole.bms);
        begin(a,
            device: bms,
            pack: const PackModel(
                chemistry: PackChemistry.lithium,
                nominalV: 51.2,
                ratedAh: 100,
                usableFraction: .9));
        void push(double soc) => bms.push(PackReading(
            at: now(),
            source: 'bms.test',
            voltage: 53,
            current: 0,
            soc: soc,
            socKind: SocKind.measured));
        push(64);
        step();
        expect(soc(), 64);
        step(const Duration(seconds: 5));
        expect(bus.value(Keys.batterySocSource), 'bms');
        expect(bus.value(Keys.batterySocAnchor), 'measured');
        push(100);
        step();
        expect(soc(), 100);
        expect(bus.value(Keys.batterySocAnchor), 'full');
      });
    });

    test(
        'a charge with no stages is full by taper (current under taperC at '
        'the absorption voltage, held)', () {
      fakeAsync((a) {
        // A shunt and a charger that says nothing: only V and A.
        final shunt = PushedPackAdapter(PackRole.shunt);
        begin(a, device: shunt);
        seedBdi(60);
        void push(double v, double amps) => shunt.push(PackReading(
            at: now(), source: 'shunt.test', voltage: v, current: amps));
        for (var i = 0; i < 60; i++) {
          push(56, 20);
          step(const Duration(seconds: 1));
        }
        expect(bus.value(Keys.batteryState), 'charging');
        expect(soc(), lessThan(99.1));
        // 220 Ah x 0.02 = 4.4 A at 2.40 V/cell x 24 = 57.6 V.
        for (var i = 0; i < 4 * 60; i++) {
          push(58.2, 4);
          step(const Duration(seconds: 1));
        }
        expect(soc(), lessThan(100), reason: 'not held long enough yet');
        for (var i = 0; i < 70; i++) {
          push(58.2, 4);
          step(const Duration(seconds: 1));
        }
        expect(soc(), 100);
        expect(bus.value(Keys.batterySocAnchor), 'full');
      });
    });
  });

  group('controller BDI', () {
    test("the charger's SOC wins over a BDI that came first", () {
      fakeAsync((a) {
        begin(a);
        put(Keys.packSocPct, 87.5);
        step(const Duration(seconds: 5));
        put(Keys.chargerAcPresent, true);
        put(Keys.chargerSocPct, 60);
        step(const Duration(seconds: 30));
        expect(soc(), 60);
        expect(bus.value(Keys.batterySocAnchor), 'charger');
      });
    });

    test("a BDI seed gives way to the charger's SOC, nothing after it", () {
      fakeAsync((a) {
        begin(a);
        seedBdi(87.5);
        expect(bus.value(Keys.batterySocAnchor), 'controller');
        put(Keys.chargerAcPresent, true);
        put(Keys.chargerSocPct, 60);
        step();
        expect(soc(), 60);
        expect(bus.value(Keys.batterySocAnchor), 'charger');
        put(Keys.chargerSocPct, 70);
        step();
        expect(soc(), 60);
      });
    });

    test('a BDI that does not move across a drive never seeds', () {
      fakeAsync((a) {
        begin(a);
        put(Keys.packSocPct, 87.5);
        // 132 A for 40 s = 1.5 Ah out, the BDI still 87.5.
        drive(132, 40);
        expect(soc(), isNull);
        expect(bus.latest(Keys.batterySocPct), isNull);
        // It moves: live after all.
        put(Keys.packSocPct, 86);
        step(const Duration(seconds: 5));
        expect(soc(), closeTo(86, .2));
        expect(bus.value(Keys.batterySocAnchor), 'controller');
      });
    });
  });

  test('restores the saved estimate less self-discharge, and saves on stop',
      () {
    fakeAsync((a) {
      final store = MemoryStore({
        'v': 1,
        'at': DateTime(2026, 10, 25, 8).toIso8601String(),
        'soc': 80.0,
        'ahSinceFull': 22.0,
        'anchor': 'full',
        'lastFull': DateTime(2026, 10, 24, 20).toIso8601String(),
      });
      begin(a, store: store);
      // Two days off at 0.3 %/day of rated, on a half-usable scale.
      expect(soc(), closeTo(78.8, .05));
      expect(bus.number(Keys.batteryAhSinceFull), closeTo(23.3, .05));
      drive(66, 60);
      unawaited(est.stop());
      a.flushMicrotasks();
      expect(store.state!['soc'] as double, closeTo(77.8, .1));
      expect(store.state!['at'], now().toIso8601String());
    });
  });

  test('a save older than two weeks is ignored', () {
    fakeAsync((a) {
      begin(a,
          store: MemoryStore({
            'v': 1,
            'at': DateTime(2026, 10, 1).toIso8601String(),
            'soc': 80.0,
          }));
      expect(soc(), isNull);
    });
  });

  group('rest voltage (lead-acid)', () {
    MemoryStore saved(
        {required Duration off,
        required Duration sinceFull,
        String anchor = 'full'}) {
      final start = DateTime(2026, 10, 27, 8);
      return MemoryStore({
        'v': 1,
        'at': start.subtract(off).toIso8601String(),
        'soc': 60.0,
        'ahSinceFull': 44.0,
        'anchor': anchor,
        'lastFull': start.subtract(sinceFull).toIso8601String(),
      });
    }

    /// The controller reading [volts] at [amps] every half second for 3 s.
    void rest(double volts, {double amps = 0.4}) {
      for (var i = 0; i < 6; i++) {
        put(Keys.packCurrent, amps);
        put(Keys.packVoltage, volts);
        step();
      }
    }

    test('after 4 h off, a steady voltage moves it half way to its SOC', () {
      fakeAsync((a) {
        begin(a,
            store: saved(
                off: const Duration(hours: 6),
                sinceFull: const Duration(days: 2)));
        final restored = est.soc!;
        // The first reading after the controller wakes can be bogus (35-46 V
        // on a pack resting at 50 V, 2026-11-06): one reading is not enough.
        put(Keys.packCurrent, 0.4);
        put(Keys.packVoltage, 40.0);
        step();
        expect(soc(), closeTo(restored, .05));
        // 2.103 V/cell = 90 % true = 80 % on the dash, held for 3 s.
        rest(2.103 * 24);
        expect(soc(), closeTo((restored + 80) / 2, .1));
        expect(bus.value(Keys.batterySocAnchor), 'rest_voltage');
        // Once per rest.
        rest(2.122 * 24);
        expect(soc(), closeTo((restored + 80) / 2, .1));
      });
    });

    test('a voltage outside nominal +-30 % never anchors, however steady', () {
      fakeAsync((a) {
        begin(a,
            store: saved(
                off: const Duration(hours: 6),
                sinceFull: const Duration(days: 2)));
        final restored = est.soc!;
        rest(30.0);
        expect(soc(), closeTo(restored, .05));
        // The check is still open for a real one.
        rest(2.103 * 24);
        expect(soc(), closeTo((restored + 80) / 2, .1));
      });
    });

    test('replaces a controller seed outright', () {
      fakeAsync((a) {
        begin(a,
            store: saved(
                off: const Duration(hours: 6),
                sinceFull: const Duration(days: 2),
                anchor: 'controller'));
        rest(2.103 * 24);
        expect(soc(), closeTo(80, .1));
      });
    });

    test('not within 12 h of a full charge (surface charge)', () {
      fakeAsync((a) {
        begin(a,
            store: saved(
                off: const Duration(hours: 6),
                sinceFull: const Duration(hours: 7)));
        final restored = est.soc!;
        rest(2.122 * 24, amps: 0);
        expect(soc(), closeTo(restored, .05));
      });
    });

    test('not under load, and not for lithium', () {
      fakeAsync((a) {
        begin(a,
            store: saved(
                off: const Duration(hours: 6),
                sinceFull: const Duration(days: 2)));
        final restored = est.soc!;
        rest(2.0 * 24, amps: 40);
        expect(est.soc, closeTo(restored, .1));
      });
      fakeAsync((a) {
        begin(a,
            pack: const PackModel(chemistry: PackChemistry.lithium),
            store: saved(
                off: const Duration(hours: 6),
                sinceFull: const Duration(days: 2)));
        final restored = est.soc!;
        rest(2.0 * 24, amps: 0);
        expect(soc(), closeTo(restored, .05));
      });
    });
  });

  test('rest table and the dash scale', () {
    expect(restVoltsToTruePct(2.122), 100);
    expect(restVoltsToTruePct(2.017), 50);
    expect(restVoltsToTruePct(1.8), 0);
    expect(restVoltsToTruePct(2.0285), closeTo(55, .1));
    expect(owner.ahPerPct, closeTo(1.1, 1e-9));
    expect(owner.cells, 24);
    expect(PackChemistry.parse('LiFePO4'), PackChemistry.lithium);
    expect(PackChemistry.parse(null), PackChemistry.flooded);
  });
}
