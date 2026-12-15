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

class CheckpointStore extends MemoryStore implements BatteryCheckpointStore {
  StateError? error;
  Completer<void>? writeGate;
  Completer<Map<String, Object?>?>? readGate;

  @override
  Future<Map<String, Object?>?> read() => readGate?.future ?? super.read();

  @override
  Future<void> write(Map<String, Object?> state) async {
    await writeGate?.future;
    await super.write(state);
  }

  @override
  void writeCheckpoint(Map<String, Object?> state) {
    if (error case final e?) throw e;
    this.state = state;
    saves++;
  }
}

/// The owner's pack: 220 Ah flooded, half usable, so 1 % = 1.1 Ah.
const owner = PackModel();

void main() {
  late FakeAsync async;
  late DateTime Function() now;

  /// How far the dash clock has been set back (a clock jump).
  var clockBack = Duration.zero;
  late VehicleBus bus;
  late BusWriter writer;
  late BatteryEstimator est;

  void put(String key, Object? v) =>
      writer.put(key, v, quality: SignalQuality.live, source: 't', at: now());

  /// Starts an estimator over a fresh bus at 2026-10-27 08:00.
  void begin(FakeAsync a,
      {MemoryStore? store,
      PackModel pack = owner,
      PackAdapter? device,
      bool lester = true}) {
    async = a;
    clockBack = Duration.zero;
    final clock = a.getClock(DateTime(2026, 10, 27, 8));
    now = () => clock.now().subtract(clockBack);
    bus = VehicleBus();
    writer = bus.claimWriter();
    // The devices' keys reach the estimate through the pack model, as on
    // the cart.
    final adapters = [
      if (device != null) device,
      if (lester) LesterPackAdapter(),
      ControllerPackAdapter()
    ];
    PackFusion(bus: bus, writer: writer, adapters: adapters, clock: now)
        .start();
    est = BatteryEstimator(
        bus: bus,
        writer: writer,
        pack: pack,
        store: store,
        clock: now,
        phaseCapable:
            adapters.any((a) => a.supports.contains(PackField.phase)));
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

  /// The Lester's status poll: the same stage, charging and AC again, at
  /// a new time (the charger sends its status every few seconds).
  void poll() {
    for (final k in [
      Keys.chargerStage,
      Keys.chargerCharging,
      Keys.chargerAcPresent
    ]) {
      final v = bus.latest(k)?.value;
      if (v != null) put(k, v);
    }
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
      put(Keys.chargerVolts, 61.5);
      step();
      expect(soc(), 99, reason: 'finish is still charging on the Lester');
      // A post-charge stage name is not completion: no outcome yet.
      put(Keys.chargerStage, 'equalize');
      step();
      expect(soc(), 99);
      put(Keys.chargerStage, 'finish');
      // Its status every few seconds through 25 min of finish.
      for (var i = 0; i < 250; i++) {
        put(Keys.chargerVolts, i.isEven ? 61.5 : 56.5);
        poll();
        step(const Duration(seconds: 6));
      }
      put(Keys.chargerStage, 'idle');
      put(Keys.chargerCharging, false);
      put(Keys.chargerAmps, 0.0);
      step(const Duration(seconds: 20));
      expect(bus.value(Keys.batteryChargeOutcome), 'complete');
      expect(soc(), 100);
      expect(bus.value(Keys.batterySocAnchor), 'full');
      expect(bus.number(Keys.batteryAhSinceFull), 0);
    });
  });

  test("the charger's 100 % during a charge is not full (Lester, 2026-12-14)",
      () {
    fakeAsync((a) {
      begin(a);
      seedBdi(82);
      // Plugged in at 82 %: the Lester says 100 % from the start, in bulk.
      put(Keys.chargerSocPct, 100);
      put(Keys.chargerStage, 'bulk');
      startCharge();
      put(Keys.chargerAmpHours, 1.1);
      step(const Duration(seconds: 6));
      expect(soc(), closeTo(82.85, .1), reason: 'counted, not the charger 100');
      expect(bus.value(Keys.batterySocAnchor), isNot('full'));
      expect(bus.number(Keys.batterySocPct), lessThan(90));
    });
  });

  /// A Lester charge on this plug-in: bulk, then [finish] in finish with
  /// pulses up to [peak] V, then idle and not charging, still plugged in.
  void lesterCharge(
      {Duration finish = const Duration(minutes: 45), double peak = 61.5}) {
    put(Keys.chargerSocPct, 100);
    put(Keys.chargerStage, 'bulk');
    put(Keys.chargerVolts, 52.0);
    startCharge();
    put(Keys.chargerStage, 'absorb');
    put(Keys.chargerVolts, 57.0);
    step();
    put(Keys.chargerStage, 'finish');
    step();
    final pulses = finish.inMinutes;
    for (var i = 0; i < pulses; i++) {
      put(Keys.chargerVolts, i.isEven ? peak : 56.5);
      poll();
      put(Keys.chargerAmps, i.isEven ? 8.0 : 0.0);
      step(const Duration(minutes: 1));
    }
    put(Keys.chargerStage, 'idle');
    put(Keys.chargerCharging, false);
    put(Keys.chargerAmps, 0.0);
    step(const Duration(seconds: 20));
  }

  test('a Lester charge that finished (45 min of finish pulses) is full', () {
    fakeAsync((a) {
      begin(a);
      seedBdi(70);
      lesterCharge();
      expect(soc(), 100);
      expect(bus.value(Keys.batterySocAnchor), 'full');
      expect(bus.number(Keys.batteryAhSinceFull), 0);
    });
  });

  test('a short finish (stopped after 5 min) keeps the counted estimate', () {
    fakeAsync((a) {
      begin(a);
      seedBdi(70);
      lesterCharge(finish: const Duration(minutes: 5));
      expect(soc(), lessThan(100));
      expect(bus.value(Keys.batterySocAnchor), isNot('full'));
    });
  });

  test('a finish that never reached absorption voltage is not full', () {
    fakeAsync((a) {
      begin(a);
      seedBdi(70);
      lesterCharge(peak: 54.0);
      expect(bus.value(Keys.batterySocAnchor), isNot('full'));
    });
  });

  test('a pause in finish (not idle) is not full, then finishing is', () {
    fakeAsync((a) {
      begin(a);
      seedBdi(70);
      put(Keys.chargerStage, 'bulk');
      startCharge();
      put(Keys.chargerStage, 'finish');
      step();
      for (var i = 0; i < 30; i++) {
        put(Keys.chargerVolts, i.isEven ? 61.5 : 56.5);
        poll();
        step(const Duration(minutes: 1));
      }
      // Charging stops for a while, the stage still finish.
      put(Keys.chargerCharging, false);
      put(Keys.chargerAmps, 0.0);
      step(const Duration(seconds: 20));
      expect(bus.value(Keys.batterySocAnchor), isNot('full'));
      final ahSince = bus.number(Keys.batteryAhSinceFull);
      expect(ahSince, greaterThan(0));
      // It goes on, then ends properly.
      put(Keys.chargerCharging, true);
      put(Keys.chargerAmps, 8.0);
      step(const Duration(seconds: 11));
      put(Keys.chargerStage, 'idle');
      put(Keys.chargerCharging, false);
      put(Keys.chargerAmps, 0.0);
      step(const Duration(seconds: 20));
      expect(bus.value(Keys.batterySocAnchor), 'full');
    });
  });

  test('stage before charging (one frame early), stopped in bulk: not full',
      () {
    fakeAsync((a) {
      begin(a);
      seedBdi(70);
      // AC, the charger's 100 and bulk arrive and are fused first...
      put(Keys.chargerAcPresent, true);
      put(Keys.chargerSocPct, 100);
      put(Keys.chargerStage, 'bulk');
      step();
      // ...then the current starts, and later stops, AC still present.
      startCharge();
      put(Keys.chargerCharging, false);
      put(Keys.chargerAmps, 0.0);
      step(const Duration(seconds: 20));
      expect(soc(), lessThan(75));
      expect(bus.value(Keys.batterySocAnchor), isNot('full'));
    });
  });

  test('a charge stopped in bulk is not full, whatever the charger says', () {
    fakeAsync((a) {
      begin(a);
      seedBdi(70);
      put(Keys.chargerSocPct, 100);
      put(Keys.chargerStage, 'bulk');
      startCharge();
      put(Keys.chargerCharging, false);
      put(Keys.chargerAmps, 0.0);
      step(const Duration(seconds: 20));
      expect(soc(), lessThan(75));
      expect(bus.value(Keys.batterySocAnchor), isNot('full'));
    });
  });

  test("plugged in idle at the charger's 100 %, no charge seen: not full", () {
    fakeAsync((a) {
      begin(a);
      seedBdi(70);
      put(Keys.chargerAcPresent, true);
      put(Keys.chargerSocPct, 100);
      step(const Duration(seconds: 6));
      expect(soc(), 70);
      expect(bus.value(Keys.batterySocAnchor), isNot('full'));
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
    /// A charger that is not a Lester: it pushes neutral phases and an
    /// outcome, and its own stage names mean nothing here.
    PushedPackAdapter genericCharger() =>
        PushedPackAdapter(PackRole.charger, supports: const {
          PackField.voltage,
          PackField.current,
          PackField.charging,
          PackField.plugged,
          PackField.phase,
          PackField.outcome,
        });

    void pushCharge(PushedPackAdapter c,
            {required double volts,
            required double amps,
            required ChargePhase phase,
            String? stage,
            ChargeOutcome? outcome,
            DateTime? outcomeAt}) =>
        c.push(PackReading(
            at: now(),
            source: 'charger.other',
            voltage: volts,
            current: amps,
            charging: amps > 0,
            plugged: true,
            stage: stage,
            phase: phase,
            outcome: outcome,
            outcomeAt: outcomeAt));

    test('any charger: complete after reaching absorption voltage is full', () {
      fakeAsync((a) {
        final c = genericCharger();
        begin(a, device: c);
        seedBdi(60);
        for (var i = 0; i < 30; i++) {
          pushCharge(c,
              volts: 52 + i * .2,
              amps: 15,
              phase: ChargePhase.charging,
              stage: 'CC');
          step(const Duration(seconds: 1));
        }
        pushCharge(c,
            volts: 58.2, amps: 3, phase: ChargePhase.topping, stage: 'CV');
        step(const Duration(seconds: 2));
        expect(bus.value(Keys.batteryState), 'charging');
        expect(soc(), lessThan(100));
        final ended = now();
        pushCharge(c,
            volts: 54,
            amps: 0,
            phase: ChargePhase.idle,
            stage: 'done',
            outcome: ChargeOutcome.complete,
            outcomeAt: ended);
        step();
        expect(soc(), 100);
        expect(bus.value(Keys.batterySocAnchor), 'full');
      });
    });

    test('any charger: complete without the voltage to show it is not full',
        () {
      fakeAsync((a) {
        final c = genericCharger();
        begin(a, device: c);
        seedBdi(60);
        for (var i = 0; i < 20; i++) {
          pushCharge(c, volts: 52, amps: 15, phase: ChargePhase.charging);
          step(const Duration(seconds: 1));
        }
        pushCharge(c,
            volts: 52,
            amps: 0,
            phase: ChargePhase.idle,
            outcome: ChargeOutcome.complete,
            outcomeAt: now());
        step();
        expect(soc(), lessThan(100));
        expect(bus.value(Keys.batterySocAnchor), isNot('full'));
      });
    });

    test('a voltage spike in the main charge is not absorption', () {
      fakeAsync((a) {
        final c = genericCharger();
        begin(a, device: c);
        seedBdi(60);
        pushCharge(c, volts: 59.5, amps: 15, phase: ChargePhase.charging);
        step(const Duration(seconds: 12));
        for (var i = 0; i < 20; i++) {
          pushCharge(c, volts: 53, amps: 4, phase: ChargePhase.topping);
          step(const Duration(seconds: 1));
        }
        pushCharge(c,
            volts: 53,
            amps: 0,
            phase: ChargePhase.idle,
            outcome: ChargeOutcome.complete,
            outcomeAt: now());
        step();
        expect(bus.value(Keys.batterySocAnchor), isNot('full'));
      });
    });

    test('absorption long before the end does not count', () {
      fakeAsync((a) {
        final c = genericCharger();
        begin(a, device: c);
        seedBdi(60);
        for (var i = 0; i < 20; i++) {
          pushCharge(c, volts: 58.5, amps: 10, phase: ChargePhase.topping);
          step(const Duration(seconds: 1));
        }
        // 40 min more, the voltage well down (a charger that lost it).
        for (var i = 0; i < 40 * 6; i++) {
          pushCharge(c, volts: 54, amps: 6, phase: ChargePhase.topping);
          step(const Duration(seconds: 10));
        }
        pushCharge(c,
            volts: 54,
            amps: 0,
            phase: ChargePhase.idle,
            outcome: ChargeOutcome.complete,
            outcomeAt: now());
        step();
        expect(bus.value(Keys.batterySocAnchor), isNot('full'));
      });
    });

    test('a steady absorption plateau to the end counts (no voltage events)',
        () {
      fakeAsync((a) {
        final c = genericCharger();
        begin(a, device: c);
        seedBdi(60);
        for (var i = 0; i < 40 * 6; i++) {
          pushCharge(c, volts: 58.5, amps: 6, phase: ChargePhase.topping);
          step(const Duration(seconds: 10));
        }
        pushCharge(c,
            volts: 58.5,
            amps: 0,
            phase: ChargePhase.idle,
            outcome: ChargeOutcome.complete,
            outcomeAt: now());
        step();
        expect(bus.value(Keys.batterySocAnchor), 'full');
      });
    });

    test('a silent sensor whose last value matched the plateau does not', () {
      fakeAsync((a) {
        final c = genericCharger();
        begin(a, device: c);
        seedBdi(60);
        for (var i = 0; i < 20; i++) {
          pushCharge(c, volts: 58.5, amps: 6, phase: ChargePhase.topping);
          step(const Duration(seconds: 1));
        }
        // The voltage reading stops at 58.5 V (its time with it); the
        // charge goes on 40 min with phases only.
        final voltsAt = now();
        for (var i = 0; i < 40 * 6; i++) {
          c.push(PackReading(
              at: now(),
              source: 'charger.other',
              voltage: 58.5,
              current: 6,
              charging: true,
              plugged: true,
              phase: ChargePhase.topping,
              fieldAt: {PackField.voltage: voltsAt}));
          step(const Duration(seconds: 10));
        }
        pushCharge(c,
            volts: 58.5,
            amps: 0,
            phase: ChargePhase.idle,
            outcome: ChargeOutcome.complete,
            outcomeAt: now());
        step();
        expect(bus.value(Keys.batterySocAnchor), isNot('full'));
      });
    });

    test('any charger: interrupted is never full, whatever the voltage', () {
      fakeAsync((a) {
        final c = genericCharger();
        begin(a, device: c);
        seedBdi(60);
        for (var i = 0; i < 20; i++) {
          pushCharge(c, volts: 59, amps: 15, phase: ChargePhase.topping);
          step(const Duration(seconds: 1));
        }
        pushCharge(c,
            volts: 55,
            amps: 0,
            phase: ChargePhase.idle,
            outcome: ChargeOutcome.interrupted,
            outcomeAt: now());
        step();
        expect(bus.value(Keys.batterySocAnchor), isNot('full'));
      });
    });

    for (final (o, full) in [
      (ChargeOutcome.complete, true),
      (ChargeOutcome.interrupted, false),
    ]) {
      test('the final SOC of a ${o.name} charge is stamped with its outcome',
          () {
        fakeAsync((a) {
          final c = genericCharger();
          begin(a, device: c);
          seedBdi(60);
          for (var i = 0; i < 20; i++) {
            pushCharge(c, volts: 59, amps: 15, phase: ChargePhase.topping);
            step(const Duration(seconds: 1));
          }
          final ended = now();
          pushCharge(c,
              volts: 55,
              amps: 0,
              phase: ChargePhase.idle,
              outcome: o,
              outcomeAt: ended);
          step();
          final end = bus.latest(Keys.batteryChargeEndSocPct)!;
          expect(end.timestamp, ended);
          expect(end.value, full ? 100 : bus.latest(Keys.batterySocPct)!.value);
          if (!full) expect(end.value, lessThan(100));
        });
      });
    }

    test('an outcome is taken once: it does not refill after a drive', () {
      fakeAsync((a) {
        final c = genericCharger();
        begin(a, device: c);
        seedBdi(60);
        for (var i = 0; i < 20; i++) {
          pushCharge(c, volts: 59, amps: 15, phase: ChargePhase.topping);
          step(const Duration(seconds: 1));
        }
        final ended = now();
        pushCharge(c,
            volts: 55,
            amps: 0,
            phase: ChargePhase.idle,
            outcome: ChargeOutcome.complete,
            outcomeAt: ended);
        step();
        expect(soc(), 100);
        drive(60, 60);
        final driven = soc()!;
        expect(driven, lessThan(100));
        // The charger is still there, still reporting the same old outcome.
        pushCharge(c,
            volts: 50,
            amps: 0,
            phase: ChargePhase.idle,
            outcome: ChargeOutcome.complete,
            outcomeAt: ended);
        step();
        expect(soc(), closeTo(driven, .01));
      });
    });

    test('a device that reports phases turns the taper rule off', () {
      fakeAsync((a) {
        final c = genericCharger();
        begin(a, device: c);
        seedBdi(90);
        // Absorption voltage at a trickle for 10 min: the taper would call
        // it full, but this charger will say when it is done.
        for (var i = 0; i < 600; i++) {
          pushCharge(c, volts: 58.5, amps: 2, phase: ChargePhase.topping);
          step(const Duration(seconds: 1));
        }
        expect(bus.value(Keys.batterySocAnchor), isNot('full'));
      });
    });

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
        begin(a, device: shunt, lester: false);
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

  group('synchronous setup checkpoint', () {
    test('failed write propagates, retry saves the still-dirty estimate', () {
      fakeAsync((a) {
        final store = CheckpointStore()
          ..state = {
            'v': 2,
            'soc': 77,
            'at': DateTime(2026, 10, 26, 8).toIso8601String()
          };
        begin(a, store: store);
        final failure = StateError('storage failure');
        store.error = failure;
        expect(est.checkpoint, throwsA(same(failure)));
        expect(store.saves, 0);
        store.error = null;
        est.checkpoint();
        expect(store.state!['soc'], closeTo(76.4, .01));
        expect(store.saves, 1);
        est.checkpoint();
        expect(store.saves, 1);
      });
    });

    test('refuses an unfinished automatic write before commit', () {
      fakeAsync((a) {
        final gate = Completer<void>();
        final store = CheckpointStore()
          ..state = {
            'v': 2,
            'soc': 72,
            'at': DateTime(2026, 10, 26, 8).toIso8601String()
          }
          ..writeGate = gate;
        begin(a, store: store);
        step(const Duration(seconds: 6));
        expect(est.checkpoint, throwsStateError);
        gate.complete();
        a.flushMicrotasks();
        est.checkpoint();
        expect(store.state!['soc'], closeTo(71.4, .01));
      });
    });

    test('a late restore after stop cannot start publishing again', () {
      fakeAsync((a) {
        final gate = Completer<Map<String, Object?>?>();
        begin(a, store: CheckpointStore()..readGate = gate);
        final subscriptions = bus.subscriberCount;
        unawaited(est.stop());
        a.flushMicrotasks();
        gate.complete({'v': 2, 'soc': 80, 'at': now().toIso8601String()});
        a.flushMicrotasks();
        step(const Duration(seconds: 10));
        expect(bus.subscriberCount, subscriptions);
        expect(bus.latest(Keys.batterySocPct), isNull);
      });
    });

    test('refuses while restoration is pending', () {
      fakeAsync((a) {
        final gate = Completer<Map<String, Object?>?>();
        begin(a, store: CheckpointStore()..readGate = gate);
        expect(est.checkpoint, throwsStateError);
        gate.complete(null);
        a.flushMicrotasks();
        est.checkpoint();
      });
    });
  });

  test('restores the saved estimate less self-discharge, and saves on stop',
      () {
    fakeAsync((a) {
      final store = MemoryStore({
        'v': BatteryEstimator.storeVersion,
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

  test('a version-1 full (maybe the charger 100 %) restores unverified', () {
    fakeAsync((a) {
      final store = MemoryStore({
        'v': 1,
        'at': DateTime(2026, 10, 27, 1).toIso8601String(),
        'soc': 100.0,
        'ahSinceFull': 0.0,
        'anchor': 'full',
        'lastFull': DateTime(2026, 10, 26, 22).toIso8601String(),
      });
      begin(a, store: store);
      expect(bus.value(Keys.batterySocAnchor), 'unverified');
      // Off 7 h: no surface-charge hold for an unverified full, and the
      // rest voltage replaces it (2.03 V/cell: well under full).
      for (var i = 0; i < 6; i++) {
        put(Keys.packCurrent, 0.4);
        put(Keys.packVoltage, 2.03 * 24);
        step();
      }
      expect(soc(), lessThan(60));
      expect(bus.value(Keys.batterySocAnchor), 'rest_voltage');
    });
  });

  test('a version-1 rest-voltage anchor is kept as it was', () {
    fakeAsync((a) {
      begin(a,
          store: MemoryStore({
            'v': 1,
            'at': DateTime(2026, 10, 27, 7).toIso8601String(),
            'soc': 64.0,
            'anchor': 'rest_voltage',
          }));
      expect(bus.value(Keys.batterySocAnchor), 'rest_voltage');
      expect(soc(), closeTo(64, .1));
    });
  });

  test('a save older than two weeks is ignored', () {
    fakeAsync((a) {
      begin(a,
          store: MemoryStore({
            'v': BatteryEstimator.storeVersion,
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
        'v': BatteryEstimator.storeVersion,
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

  group('unknown chemistry: nothing is guessed', () {
    const unknown = PackModel(chemistry: PackChemistry.unknown);

    test('an explicit cell count supplies no chemistry-specific inference', () {
      fakeAsync((a) {
        const described =
            PackModel(chemistry: PackChemistry.unknown, seriesCells: 16);
        expect(described.cells, 16);
        begin(a, pack: described);
        lesterCharge();
        expect(bus.value(Keys.batteryChargeOutcome), 'complete');
        expect(soc(), isNull);
      });
    });

    test('no seed from the controller or the charger', () {
      fakeAsync((a) {
        begin(a, pack: unknown);
        put(Keys.chargerSocPct, 60);
        seedBdi(80);
        step(const Duration(minutes: 2));
        expect(soc(), isNull);
        expect(bus.latest(Keys.batterySocPct), isNull);
      });
    });

    test('a complete charge to Lester finish volts is logged, not full', () {
      fakeAsync((a) {
        begin(a, pack: unknown);
        lesterCharge();
        expect(bus.value(Keys.batteryChargeOutcome), 'complete');
        expect(soc(), isNull);
        expect(bus.latest(Keys.batterySocPct), isNull);
      });
    });

    test('no taper full from voltage and current alone', () {
      fakeAsync((a) {
        final shunt = PushedPackAdapter(PackRole.shunt);
        begin(a, device: shunt, lester: false, pack: unknown);
        for (var i = 0; i < 10 * 60; i++) {
          shunt.push(PackReading(
              at: now(), source: 'shunt.test', voltage: 58.2, current: 4));
          step(const Duration(seconds: 1));
        }
        expect(soc(), isNull);
      });
    });

    test('a measured SOC passes through; charger Ah adds nothing to it', () {
      fakeAsync((a) {
        final bms = PushedPackAdapter(PackRole.bms);
        begin(a, device: bms, pack: unknown);
        bms.push(PackReading(
            at: now(),
            source: 'bms.test',
            voltage: 50,
            current: 0,
            soc: 40,
            socKind: SocKind.measured));
        step();
        expect(soc(), 40);
        startCharge();
        put(Keys.chargerAmpHours, 11.0);
        step(const Duration(seconds: 6));
        expect(soc(), 40, reason: 'no charge efficiency to credit it with');
        expect(bus.value(Keys.batterySocAnchor), 'measured');
      });
    });

    void measured(PushedPackAdapter bms, double soc,
            {double amps = 0, DateTime? at}) =>
        bms.push(PackReading(
            at: at ?? now(),
            source: 'bms.test',
            voltage: 52,
            current: amps,
            soc: soc,
            socKind: SocKind.measured));

    test('a reading that turns measured at the same percentage is shown', () {
      fakeAsync((a) {
        final bms = PushedPackAdapter(PackRole.bms);
        begin(a, device: bms, pack: unknown);
        bms.push(PackReading(
            at: now(),
            source: 'bms.test',
            voltage: 52,
            current: 0,
            soc: 40,
            socKind: SocKind.estimated));
        step();
        expect(soc(), isNull);
        for (var i = 0; i < 11; i++) {
          measured(bms, 40);
          step(const Duration(seconds: 1));
        }
        expect(soc(), 40);
        expect(bus.number(Keys.batterySocPct), 40);
        expect(bus.value(Keys.batterySocAnchor), 'measured');
      });
    });

    test('the same percentage is shown again after it lapsed', () {
      fakeAsync((a) {
        final bms = PushedPackAdapter(PackRole.bms);
        begin(a, device: bms, pack: unknown);
        measured(bms, 40);
        step(const Duration(minutes: 3));
        expect(soc(), isNull);
        measured(bms, 40);
        step();
        expect(soc(), 40);
      });
    });

    test(
        'an older reading delivered later changes neither the display nor '
        'the final SOC', () {
      fakeAsync((a) {
        final bms = PushedPackAdapter(PackRole.bms);
        begin(a, device: bms, pack: unknown);
        step(const Duration(seconds: 10));
        final t = now();
        measured(bms, 91, at: t);
        step();
        measured(bms, 80, at: t.subtract(const Duration(seconds: 1)));
        step();
        expect(bus.number(Keys.batteryDeviceSocPct), 80,
            reason: 'the older reading did reach the bus');
        writer.put(Keys.batteryChargeOutcome, 'complete',
            quality: SignalQuality.live, source: 't', at: t);
        step();
        expect(soc(), 91);
        expect(bus.number(Keys.batteryChargeEndSocPct), 91);
      });
    });

    test('a reading dated in the future is ignored; current ones still count',
        () {
      fakeAsync((a) {
        final bms = PushedPackAdapter(PackRole.bms);
        begin(a, device: bms, pack: unknown);
        measured(bms, 99, at: now().add(const Duration(days: 3)));
        step();
        expect(soc(), isNull);
        for (var i = 0; i < 15; i++) {
          measured(bms, 42);
          step(const Duration(seconds: 1));
        }
        expect(soc(), 42);
        writer.put(Keys.batteryChargeOutcome, 'complete',
            quality: SignalQuality.live, source: 't', at: now());
        step();
        expect(bus.number(Keys.batteryChargeEndSocPct), 42);
      });
    });

    test('after the dash clock goes back, new readings establish the SOC', () {
      fakeAsync((a) {
        final bms = PushedPackAdapter(PackRole.bms);
        begin(a, device: bms, pack: unknown);
        measured(bms, 99);
        step();
        expect(soc(), 99);
        clockBack = const Duration(days: 3); // the clock jumps back
        for (var i = 0; i < 15; i++) {
          measured(bms, 42);
          step(const Duration(seconds: 1));
        }
        expect(soc(), 42);
        writer.put(Keys.batteryChargeOutcome, 'complete',
            quality: SignalQuality.live, source: 't', at: now());
        step();
        expect(bus.number(Keys.batteryChargeEndSocPct), 42);
      });
    });

    test('a charge after the clock went back gets its own final SOC', () {
      fakeAsync((a) {
        final bms = PushedPackAdapter(PackRole.bms);
        begin(a, device: bms, pack: unknown);
        void outcome(Object? v) => writer.put(Keys.batteryChargeOutcome, v,
            quality: SignalQuality.live, source: 't', at: now());
        measured(bms, 99);
        step();
        outcome('complete');
        step();
        expect(bus.number(Keys.batteryChargeEndSocPct), 99);
        outcome(null); // the next charge begins
        step();
        clockBack = const Duration(days: 3);
        for (var i = 0; i < 15; i++) {
          measured(bms, 42);
          step(const Duration(seconds: 1));
        }
        final end = now();
        outcome('complete');
        step();
        final last = bus.latest(Keys.batteryChargeEndSocPct)!;
        expect(last.asDouble, 42);
        expect(last.timestamp, end);
        // The same outcome delivered again (a backend restart) is not a
        // second charge: its final SOC stays the one it was taken with.
        measured(bms, 41);
        step();
        writer.put(Keys.batteryChargeOutcome, 'complete',
            quality: SignalQuality.live, source: 't', at: end);
        step();
        expect(bus.number(Keys.batteryChargeEndSocPct), 42);
        expect(bus.latest(Keys.batteryChargeEndSocPct)!.timestamp, end);
      });
    });

    test('an outcome dated in the future is ignored and blocks nothing', () {
      fakeAsync((a) {
        final bms = PushedPackAdapter(PackRole.bms);
        begin(a, device: bms, pack: unknown);
        measured(bms, 60);
        step();
        writer.put(Keys.batteryChargeOutcome, 'complete',
            quality: SignalQuality.live,
            source: 't',
            at: now().add(const Duration(days: 3)));
        step();
        expect(bus.value(Keys.batteryChargeEndSocPct), isNull);
        writer.put(Keys.batteryChargeOutcome, null,
            quality: SignalQuality.live, source: 't', at: now());
        step(); // the next charge begins
        final end = now();
        writer.put(Keys.batteryChargeOutcome, 'complete',
            quality: SignalQuality.live, source: 't', at: end);
        step();
        expect(bus.number(Keys.batteryChargeEndSocPct), 60);
        expect(bus.latest(Keys.batteryChargeEndSocPct)!.timestamp, end);
      });
    });

    test('of two readings with the same time, the one delivered last wins', () {
      fakeAsync((a) {
        final bms = PushedPackAdapter(PackRole.bms);
        begin(a, device: bms, pack: unknown);
        step(const Duration(seconds: 10));
        final t = now();
        measured(bms, 91, at: t);
        step();
        measured(bms, 92, at: t);
        step();
        writer.put(Keys.batteryChargeOutcome, 'complete',
            quality: SignalQuality.live, source: 't', at: t);
        step();
        expect(soc(), 92);
        expect(bus.number(Keys.batteryChargeEndSocPct), 92);
      });
    });

    test('regen or draw never moves a measurement; a real 100 is still full',
        () {
      fakeAsync((a) {
        final bms = PushedPackAdapter(PackRole.bms);
        begin(a, device: bms, pack: unknown);
        measured(bms, 99.8);
        step();
        drive(-66, 60); // regen into the pack
        expect(soc(), 99.8);
        expect(bus.value(Keys.batterySocSource), 'bms');
        measured(bms, 99.8);
        step();
        drive(66, 60); // draw
        expect(soc(), 99.8);
        measured(bms, 100);
        step();
        expect(soc(), 100);
        expect(bus.value(Keys.batterySocAnchor), 'full');
      });
    });

    test(
        'a measurement taken before a charge is withdrawn, never the final '
        'SOC; a fresh one restores it', () {
      fakeAsync((a) {
        final bms = PushedPackAdapter(PackRole.bms);
        begin(a, device: bms, pack: unknown);
        measured(bms, 40);
        step();
        expect(bus.number(Keys.batterySocPct), 40);
        final takenAt = bus.latest(Keys.batterySocPct)!.timestamp;
        step(const Duration(seconds: 30));
        expect(bus.latest(Keys.batterySocPct)!.timestamp, takenAt,
            reason: 'republishing keeps the measurement time');
        lesterCharge();
        expect(bus.value(Keys.batteryChargeOutcome), 'complete');
        expect(soc(), isNull);
        expect(bus.value(Keys.batterySocPct), isNull);
        expect(bus.value(Keys.batteryChargeEndSocPct), isNull,
            reason: 'no final SOC without a current measurement');
        measured(bms, 95);
        step();
        expect(soc(), 95);
        expect(bus.number(Keys.batterySocPct), 95);
      });
    });

    test('a measurement near the end of a charge is its final SOC', () {
      fakeAsync((a) {
        final bms = PushedPackAdapter(PackRole.bms);
        begin(a, device: bms, pack: unknown);
        measured(bms, 60);
        step();
        startCharge();
        step(const Duration(minutes: 3));
        expect(soc(), isNull, reason: 'past the hold, nothing newer');
        measured(bms, 97);
        step();
        put(Keys.batteryChargeOutcome, 'complete');
        step();
        expect(soc(), 97);
        expect(bus.number(Keys.batteryChargeEndSocPct), 97);
      });
    });

    test('a steady reader past the hold stays shown, with its own time', () {
      fakeAsync((a) {
        final bms = PushedPackAdapter(PackRole.bms);
        begin(a, device: bms, pack: unknown);
        for (var i = 0; i < 181; i++) {
          measured(bms, 40);
          step(const Duration(seconds: 1));
        }
        expect(soc(), 40);
        expect(bus.number(Keys.batterySocPct), 40);
        expect(bus.value(Keys.batterySocSource), 'bms');
        final age = now().difference(bus.latest(Keys.batterySocPct)!.timestamp);
        expect(age, lessThan(const Duration(seconds: 6)));
        // Then silence: withdrawn after the hold.
        step(const Duration(minutes: 3));
        expect(soc(), isNull);
        expect(bus.value(Keys.batterySocPct), isNull);
      });
    });

    test(
        'a same-percentage estimated reading does not keep a measurement '
        'alive or relabel it', () {
      fakeAsync((a) {
        final bms = PushedPackAdapter(PackRole.bms);
        begin(a, device: bms, pack: unknown);
        measured(bms, 40);
        step();
        for (var i = 0; i < 181; i++) {
          bms.push(PackReading(
              at: now(),
              source: 'bms.test',
              voltage: 52,
              current: 0,
              soc: 40,
              socKind: SocKind.estimated));
          step(const Duration(seconds: 1));
          if (soc() != null) {
            expect(bus.value(Keys.batterySocSource), 'bms');
            expect(bus.value(Keys.batterySocAnchor), 'measured');
          }
        }
        expect(soc(), isNull);
      });
    });

    group('final SOC comes from a reading before the outcome', () {
      void outcomeAt(DateTime t) =>
          writer.put(Keys.batteryChargeOutcome, 'complete',
              quality: SignalQuality.live, source: 't', at: t);

      test('a reading after the outcome time is not it (late outcome)', () {
        fakeAsync((a) {
          final bms = PushedPackAdapter(PackRole.bms);
          begin(a, device: bms, pack: unknown);
          final t = now();
          step(const Duration(seconds: 5));
          measured(bms, 93);
          step();
          outcomeAt(t);
          step();
          expect(bus.value(Keys.batteryChargeEndSocPct), isNull);
          expect(soc(), 93, reason: 'still the current display value');
        });
      });

      test('a reading shortly before is', () {
        fakeAsync((a) {
          final bms = PushedPackAdapter(PackRole.bms);
          begin(a, device: bms, pack: unknown);
          measured(bms, 91);
          step(const Duration(seconds: 30));
          measured(bms, 99); // after the outcome below
          final t = now().subtract(const Duration(seconds: 1));
          step();
          outcomeAt(t);
          step();
          expect(bus.number(Keys.batteryChargeEndSocPct), 91);
        });
      });

      for (final (offset, eligible) in [
        (Duration.zero, true),
        (const Duration(minutes: 2), true),
        (const Duration(minutes: 2, microseconds: 1), false),
      ]) {
        test(
            'a reading ${offset.inMicroseconds} us before: '
            '${eligible ? '' : 'not '}eligible', () {
          fakeAsync((a) {
            final bms = PushedPackAdapter(PackRole.bms);
            begin(a, device: bms, pack: unknown);
            final readAt = now();
            measured(bms, 77);
            step(offset + const Duration(seconds: 1));
            outcomeAt(readAt.add(offset));
            step();
            expect(
                bus.value(Keys.batteryChargeEndSocPct), eligible ? 77 : isNull);
          });
        });
      }
    });

    test('a saved estimate is not restored', () {
      fakeAsync((a) {
        final store = MemoryStore({
          'v': BatteryEstimator.storeVersion,
          'at': DateTime(2026, 10, 26, 8).toIso8601String(),
          'soc': 80.0,
          'ahSinceFull': 22.0,
          'anchor': 'rest_voltage',
        });
        begin(a, store: store, pack: unknown);
        expect(soc(), isNull);
      });
    });

    test('no rest-voltage reading', () {
      expect(unknown.cells, isNull);
      expect(PackChemistry.unknown.isLeadAcid, isFalse);
      expect(PackChemistry.unknown.isSealed, isFalse);
      expect(PackChemistry.unknown.isKnown, isFalse);
    });
  });

  test('chemistry names: missing keeps flooded, unrecognised is unknown', () {
    expect(PackChemistry.parse(null), PackChemistry.flooded);
    expect(PackChemistry.parse('flooded'), PackChemistry.flooded);
    expect(PackChemistry.parse('AGM'), PackChemistry.agm);
    expect(PackChemistry.parse('gel'), PackChemistry.gel);
    expect(PackChemistry.parse('LiFePO4'), PackChemistry.lithium);
    expect(PackChemistry.parse('unknown'), PackChemistry.unknown);
    expect(PackChemistry.parse('nickel-iron'), PackChemistry.unknown);
    expect(PackChemistry.parse(''), PackChemistry.unknown);
    for (final c in PackChemistry.values.where((c) => c.isKnown)) {
      expect(c.chargeEfficiency, isNotNull, reason: c.name);
      expect(c.cellVolts, isNotNull, reason: c.name);
    }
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
