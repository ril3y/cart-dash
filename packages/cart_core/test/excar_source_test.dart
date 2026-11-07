import 'dart:typed_data';

import 'package:cart_core/cart_core.dart';
import 'package:cart_core/io.dart';
import 'package:cart_core/src/cart_inputs.dart';
import 'package:cart_core/src/excar_source.dart';
import 'package:excar_driver/excar_driver.dart';
import 'package:excar_tables/excar_tables.dart';
import 'package:excar_tables/io.dart';
import 'package:test/test.dart';

import 'helpers.dart';

const fastController =
    ExcarControllerConfig(responseTimeout: Duration(milliseconds: 5));

typedef Sample = ({
  double t,
  double? mph,
  double? kw,
  String? limit,
  String? gear,
  List<Object?> alarms,
  SignalQuality? limitQuality,
});

Sample sample(double t, VehicleBus bus) => (
      t: t,
      mph: bus.number(Keys.speedMph),
      kw: bus.number(Keys.powerKw),
      limit: bus.text(Keys.ctrlLimitReason),
      gear: bus.text(Keys.gear),
      alarms: bus.latest(Keys.alarmNames)?.asList ?? const [],
      limitQuality: bus.latest(Keys.ctrlLimitReason)?.quality,
    );

/// Passes writes through but swallows every reply while [mute] is set.
class MuteLink implements SerialLink {
  MuteLink(this.inner);
  final SerialLink inner;
  bool mute = false;
  @override
  Future<void> write(Uint8List data) => inner.write(data);
  @override
  Future<Uint8List> read(
      {required Duration timeout, int maxBytes = 512}) async {
    if (mute) {
      await inner.flush();
      await Future<void>.delayed(timeout);
      return Uint8List(0);
    }
    return inner.read(timeout: timeout, maxBytes: maxBytes);
  }

  @override
  Future<void> flush() => inner.flush();
  @override
  Future<void> close() => inner.close();
}

void main() {
  late CartAssets assets;
  late ExcarTableStore tables;
  setUpAll(() async {
    assets = await loadPackageAssets();
    tables = await packageTableStore();
  });

  late MuteLink lastLink;
  late SimTarget lastTarget;
  late VarTable lastTable;

  // The owner's cart profile inputs (apps/cart_dash/assets/cart/
  // cart_profile.json `controller` + `inputs`), as the app hands them in.
  final ownerCart = cartInputsMap(CartInputs.fromProfile(
    name: 'White 6-seater (2023)',
    controller: {
      'table': 'TFW-P0301',
      'firmware': '3.1',
      'configId': 149,
      'swId': 4,
    },
    inputs: {
      'park_brake': {
        'var': 'DISignal',
        'bit': 14,
        'activeLow': true,
        'verified': '2026-10-26',
      },
      'brake_pedal': null,
      'gear_forward': {'var': 'FwdDI', 'verified': '2026-10-26'},
      'gear_reverse': {'var': 'RevDI', 'verified': '2026-10-26'},
      'throttle_switch': {'var': 'ThrottleDI', 'verified': '2026-10-26'},
    },
  ));

  Future<(ExcarBusSource, VehicleBus, FakeClock)> rig(
      {bool drive = true,
      Map<String, int> poke = const {},
      bool withCart = true,
      bool invert = false,
      double? nominalPackV = 48}) async {
    final clock = FakeClock();
    final table = await tables.varTable('TFW-P0301');
    final link = MuteLink(SimulatedExcarLink.fromSeed(assets.simSeedJson!,
        scenarioTable: drive ? table : null, elapsed: () => clock.elapsed));
    lastLink = link;
    final target = lastTarget = (link.inner as SimulatedExcarLink).target;
    lastTable = table;
    for (final e in poke.entries) {
      target.setU16(table[e.key].addr, e.value);
    }
    final bus = VehicleBus();
    final src = ExcarBusSource(
        link: link,
        tables: tables,
        writer: bus.claimWriter(),
        mode: SourceMode.sim,
        controllerConfig: fastController,
        cartInputs: withCart ? ownerCart : null,
        defaultInputMaps: await tables.inputMaps(),
        nominalPackV: nominalPackV,
        invertPackCurrent: invert,
        clock: clock.now);
    expect(await src.connect(), isTrue);
    return (src, bus, clock);
  }

  /// Past the wake hold-back on `pack.voltage`.
  const awake = Duration(seconds: 3);

  test('parked (no scenario): values from the owner dump, sim quality',
      () async {
    final (src, bus, clock) = await rig(drive: false);
    clock.advance(awake);
    await src.step();
    expect(bus.text(Keys.ctrlLink), 'connected');
    expect(bus.number(Keys.packVoltage), 50.41);
    expect(bus.number(Keys.packSocPct), 96.2);
    expect(bus.number(Keys.speedMph), 0);
    expect(bus.text(Keys.gear), 'N');
    expect(bus.number(Keys.ctrlOdometerKm), 232.8);
    expect(bus.number(Keys.ctrlIgbtTempC), 35);
    expect(bus.number(Keys.ctrlUvDeratePct), 100);
    expect(bus.latest(Keys.ctrlLimitReason)!.value, isNull);
    expect(bus.latest(Keys.alarmCodes)!.asList, isEmpty);
    expect(bus.latest(Keys.faultCodes)!.asList, isEmpty);
    for (final s in bus.snapshot().values) {
      expect(s.quality, SignalQuality.sim, reason: s.key);
    }
    expect(bus.latest(Keys.packVoltage)!.source, 'excar.sim');
    expect(bus.latest(Keys.packVoltage)!.unit, 'V');
    await src.close();
    expect(bus.text(Keys.ctrlLink), 'off');
  });

  test(
      'scripted drive: speed to 25 mph; limit chip goes Power limited -> '
      'Speed cap 25 -> Battery sag (+ UnderVoltageCutback alarm); regen',
      () async {
    final (src, bus, clock) = await rig();
    final samples = <Sample>[];
    for (var i = 1; i <= 600; i++) {
      clock.advance(const Duration(milliseconds: 100));
      await src.step();
      samples.add(sample(i / 10, bus));
    }
    Iterable<Sample> during(double a, double b) =>
        samples.where((s) => s.t >= a && s.t < b);
    Set<String?> chips(double a, double b) =>
        during(a, b).map((s) => s.limit).toSet();

    // Parked, Forward selected, nothing limits.
    expect(chips(0.5, 3), {null});
    expect(during(0.5, 3).every((s) => s.mph == 0 && s.gear == 'F'), isTrue);
    // Launch: full pedal at 350 A.
    expect(chips(3.3, 8), contains('Power limited'));
    // Creep to the cap.
    expect(chips(17, 20), contains('Speed cap 25'));
    final top = samples.map((s) => s.mph ?? 0).reduce((a, b) => a > b ? a : b);
    expect(top, closeTo(25, 0.2));
    // Cruise at 70 % pedal: the chip clears after the hold.
    expect(chips(23, 30), {null});
    // Hill: sag below 43.33 V, alarm raised by the scenario.
    expect(chips(33, 38), contains('Battery sag'));
    expect(during(33, 38).any((s) => s.alarms.contains('UnderVoltageCutback')),
        isTrue);
    expect(chips(33, 38).contains('Thermal'), isFalse);
    expect(during(41, 45).last.alarms, isEmpty, reason: 'alarm clears');
    // Regen: negative power, then parked again.
    expect(during(46, 54).any((s) => (s.kw ?? 0) < -1), isTrue);
    expect(chips(57, 60.1), {null});
    expect(samples.last.mph, 0);
    // Every chip value is one of the four labels.
    expect(
        samples.map((s) => s.limit).whereType<String>().toSet(),
        everyElement(
            isIn(['Speed cap 25', 'Power limited', 'Battery sag', 'Thermal'])));
    expect(samples.where((s) => s.limit != null).first.limitQuality,
        SignalQuality.sim);
    // Cross-check speed from rpm agrees with VehSpeedKmh in the sim.
    expect(bus.number(Keys.speedFromRpmMph), closeTo(0, 0.1));
    await src.close();
  });

  test(
      "the profile's invertPackCurrent flips pack.current and power once, "
      'at the source', () async {
    final (a, busA, clockA) = await rig();
    final (b, busB, clockB) = await rig(invert: true);
    var compared = 0;
    for (var i = 0; i < 120; i++) {
      clockA.advance(const Duration(milliseconds: 100));
      clockB.advance(const Duration(milliseconds: 100));
      await a.step();
      await b.step();
      final x = busA.number(Keys.packCurrent),
          y = busB.number(Keys.packCurrent);
      if (x == null || y == null || x == 0) continue;
      expect(y, -x);
      expect(busB.number(Keys.powerKw),
          closeTo(-busA.number(Keys.powerKw)!, 1e-9));
      compared++;
    }
    expect(compared, greaterThan(10));
    await a.close();
    await b.close();
  });

  group('pack voltage after a wake', () {
    void setVolts(double times) {
      final a = lastTable['DCVoltage'].addr;
      lastTarget.setU16(a, (lastTarget.u16(a) * times).round());
    }

    test('held back for 3 s after connect, then published', () async {
      final (src, bus, clock) = await rig(drive: false);
      for (var i = 0; i < 29; i++) {
        clock.advance(const Duration(milliseconds: 100));
        await src.step();
      }
      expect(bus.latest(Keys.packVoltage), isNull);
      expect(bus.latest(Keys.powerKw), isNull);
      expect(bus.latest(Keys.ctrlUvDeratePct), isNull);
      expect(bus.number(Keys.speedMph), 0, reason: 'the rest is not held');
      clock.advance(const Duration(milliseconds: 100));
      await src.step();
      expect(bus.number(Keys.packVoltage), 50.41);
      await src.close();
    });

    test('outside nominal +-30 % is never published', () async {
      final (src, bus, clock) = await rig(drive: false);
      clock.advance(awake);
      await src.step();
      expect(bus.number(Keys.packVoltage), 50.41);
      // 50.41 V x 0.6 = 30.2 V on a 48 V pack, held long enough for the
      // driver's jump gate to accept it.
      setVolts(.6);
      for (var i = 0; i < 10; i++) {
        clock.advance(const Duration(milliseconds: 100));
        await src.step();
      }
      expect(bus.number(Keys.packVoltage), 50.41);
      expect(bus.latest(Keys.ctrlLimitReason)!.value, isNull,
          reason: 'no sag from a bogus reading');
      await src.close();
    });

    test('with no nominal, a reading must agree with the one before', () async {
      final (src, bus, clock) = await rig(drive: false, nominalPackV: null);
      clock.advance(awake);
      await src.step();
      expect(bus.latest(Keys.packVoltage), isNull, reason: 'nothing before');
      clock.advance(const Duration(milliseconds: 100));
      await src.step();
      expect(bus.number(Keys.packVoltage), 50.41);
      setVolts(.75);
      clock.advance(const Duration(milliseconds: 100));
      await src.step();
      expect(bus.number(Keys.packVoltage), 50.41, reason: 'a jump');
      clock.advance(const Duration(milliseconds: 100));
      await src.step();
      expect(bus.number(Keys.packVoltage), closeTo(50.41 * .75, .05),
          reason: 'it held');
      await src.close();
    });
  });

  group('input map: park brake / brake pedal', () {
    const owner = 'cart-profile';
    const vendor = 'excar-vendor-default-tfw-p030x';

    Future<void> tick(ExcarBusSource src, FakeClock clock) async {
      clock.advance(const Duration(milliseconds: 100));
      await src.step();
    }

    test("the owner's controller: verified map, DISignal polled", () async {
      final (src, bus, clock) = await rig(drive: false);
      expect(src.inputMap!.map!.id, owner);
      expect(src.inputMap!.origin, InputMapOrigin.cartProfile);
      expect(src.inputMap!.mismatch, isNull);
      await tick(src, clock);
      expect(bus.text(Keys.ctrlInputMap), owner);
      expect(bus.latest(Keys.ctrlInputsVerified)!.asList,
          ['park_brake', 'gear_forward', 'gear_reverse', 'throttle_switch']);
      // The dump: DISignal 0x0025, bit 14 clear = parking brake set.
      expect(bus.latest(Keys.parkBrake)?.asBool, isTrue);
      expect(bus.latest(Keys.parkBrake)!.isFresh, isTrue);
      // The pedal is not sensed on this cart: never published.
      expect(bus.latest(Keys.brakePedal), isNull);
      await src.close();
    });

    test('bit 14 set (0x4025) = released', () async {
      final (src, bus, clock) =
          await rig(drive: false, poke: {'DISignal': 0x4025});
      await tick(src, clock);
      expect(bus.latest(Keys.parkBrake)?.asBool, isFalse);
      await src.close();
    });

    test('scripted drive: set while parked, released while driving', () async {
      final (src, bus, clock) = await rig();
      final seen = <double, bool?>{};
      for (var i = 1; i <= 600; i++) {
        await tick(src, clock);
        seen[i / 10] = bus.latest(Keys.parkBrake)?.asBool;
      }
      expect(seen[1.5], isTrue, reason: 'parked');
      expect(seen[25.0], isFalse, reason: 'cruising');
      expect(seen[59.0], isTrue, reason: 'parked again');
      await src.close();
    });

    test('another configuration: vendor default, unverified', () async {
      final (src, bus, clock) =
          await rig(drive: false, poke: {'ConfigurationID': 150});
      expect(src.inputMap!.map!.id, vendor);
      expect(src.inputMap!.origin, InputMapOrigin.vendorDefault);
      expect(src.inputMap!.mismatch, contains('configuration 149'));
      expect(src.inputMap!.mismatch, contains('configuration 150'));
      await tick(src, clock);
      expect(bus.text(Keys.ctrlInputMap), vendor);
      expect(bus.latest(Keys.ctrlInputsVerified)!.asList, isEmpty);
      // The dump: HandBrakeState 1, BrakeState 0.
      expect(bus.latest(Keys.parkBrake)?.asBool, isTrue);
      expect(bus.latest(Keys.brakePedal)?.asBool, isFalse);
      await src.close();
    });

    test('no cart profile inputs: vendor default, no mismatch', () async {
      final (src, bus, clock) = await rig(drive: false, withCart: false);
      expect(src.inputMap!.map!.id, vendor);
      expect(src.inputMap!.mismatch, isNull);
      await tick(src, clock);
      expect(bus.latest(Keys.parkBrake)?.asBool, isTrue);
      await src.close();
    });

    test('goes stale with the link', () async {
      final (src, bus, clock) = await rig(drive: false);
      await tick(src, clock);
      lastLink.mute = true;
      await src.run();
      expect(bus.latest(Keys.parkBrake)!.isStale, isTrue);
    });
  });

  test('a silent controller: values go stale, the loop ends, link lost',
      () async {
    final (src, bus, clock) = await rig(drive: false);
    clock.advance(awake);
    await src.step();
    expect(bus.latest(Keys.packVoltage)!.isFresh, isTrue);
    lastLink.mute = true;
    clock.advance(const Duration(milliseconds: 100));
    await src.step();
    expect(bus.latest(Keys.packVoltage)!.isStale, isTrue);
    expect(bus.number(Keys.packVoltage), 50.41, reason: 'last good value');
    expect(bus.latest(Keys.ctrlLimitReason)!.isStale, isTrue);
    await src.run(); // returns once the controller needs a reconnect
    expect(src.needsReconnect, isTrue);
    expect(bus.text(Keys.ctrlLink), 'lost');
    expect(bus.latest(Keys.speedMph)!.isStale, isTrue);
    expect(bus.latest(Keys.ctrlIgbtTempC)!.isStale, isTrue);
  });

  test('a stop before run() is sticky: run() returns at once', () async {
    final (src, _, _) = await rig(drive: false);
    src.stop();
    await src.run().timeout(const Duration(seconds: 1));
    expect(src.isRunning, isFalse);
    expect(src.stopRequested, isTrue);
    await src.close();
  });
}
