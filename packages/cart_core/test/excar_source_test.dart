import 'dart:async';
import 'dart:typed_data';

import 'package:cart_core/cart_core.dart';
import 'package:cart_core/io.dart';
import 'package:cart_core/src/cart_inputs.dart';
import 'package:cart_core/src/excar_source.dart';
import 'package:excar_driver/excar_driver.dart';
import 'package:excar_protocol/tuning_write.dart';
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
class MuteLink implements SerialLink, TuningWriteLink {
  MuteLink(this.inner);
  final SerialLink inner;
  bool mute = false;

  /// Frames sent (one per transaction attempt).
  int writes = 0;

  /// The next read waits for this (once), to hold a transaction mid-way.
  Completer<void>? gate;

  /// Called before every read (e.g. to advance a fake clock per exchange).
  void Function()? onRead;
  @override
  Future<void> write(Uint8List data) {
    writes++;
    return inner.write(data);
  }

  @override
  Future<Uint8List> read(
      {required Duration timeout, int maxBytes = 512}) async {
    onRead?.call();
    final g = gate;
    if (g != null) {
      gate = null;
      await g.future;
    }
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

  /// Forwards the narrow tuning write when the inner link carries it.
  @override
  Future<void> writeTuning(TuningWriteFrame f) {
    writes++;
    final i = inner;
    if (i is! TuningWriteLink) throw ExcarWriteUnavailable('inner');
    return i.writeTuning(f);
  }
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
      bool tuning = false,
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
        tuningWrites: tuning,
        clock: clock.now,
        monotonic: () => clock.elapsed);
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

  group('launch capture (read only; the source drives the lifecycle)', () {
    tearDown(() => LaunchCapture.sink = null);

    /// Frames in a plain cycle: the fewest over a full fault-mask period
    /// (every 10th cycle also reads the masks; a new plan's first cycle
    /// reads every slow block).
    Future<int> framesPerStep(ExcarBusSource src) async {
      await src.step();
      var fewest = 1 << 30;
      for (var i = 0; i < 11; i++) {
        final before = lastLink.writes;
        await src.step();
        final n = lastLink.writes - before;
        if (n < fewest) fewest = n;
      }
      return fewest;
    }

    test('no request: no capture, and the normal poll plan', () async {
      final sink = FakeCaptureSink();
      LaunchCapture.sink = sink;
      final (src, _, clock) = await rig(drive: false);
      final base = await framesPerStep(src);
      clock.advance(const Duration(seconds: 2));
      await src.step();
      expect(sink.begun, isEmpty);
      expect(sink.records, isEmpty);
      expect(src.capturing, isFalse);
      expect(await framesPerStep(src), base);
    });

    test(
        'requested: header (identity, units, tune snapshot) then one record per '
        'cycle with values, raw, read ages; ending restores the plan without '
        'a reconnect; a new request starts a new capture', () async {
      final sink = FakeCaptureSink();
      LaunchCapture.sink = sink;
      final (src, _, clock) =
          await rig(drive: false, poke: {'SpeedRef': 1234, 'ThroOpening': 0});
      final base = await framesPerStep(src);

      sink.requested = true;
      clock.advance(const Duration(seconds: 2));
      await src.step();
      expect(src.capturing, isTrue);
      expect(sink.begun, hasLength(1));
      expect(sink.requested, isFalse, reason: 'begin consumed the request');
      final h = sink.begun.single;
      expect(h['table'], 'TFW-P0301');
      expect((h['identity']! as Map)['fwId'], isA<int>());
      expect((h['units']! as Map)['SpeedRef'], 'RPM');
      final params = h['params']! as Map;
      expect((params['ThroMap1']! as Map)['raw'], 1000);
      expect((params['ThroMap1']! as Map)['value'], 10);
      expect(params.containsKey('InterfaceParameterRetain'), isTrue);
      expect(h['invertPackCurrent'], isA<bool>());

      final launch = await framesPerStep(src);
      expect(launch, greaterThan(base), reason: 'the launch reads were added');
      final r = sink.records.last;
      expect(r['t'], isA<int>());
      expect(r['m'], isA<int>());
      expect(r['cms'], isA<int>());
      final v = r['v']! as Map;
      for (final n in LaunchCapture.vars) {
        expect(v.containsKey(n), isTrue, reason: n);
      }
      final sr = v['SpeedRef']! as List;
      expect(sr[0], 1234);
      expect(sr[1], 1234);
      expect(sr[2], isA<int>());
      expect(sr[3], isA<int>());
      expect(sr[2] as int, greaterThanOrEqualTo(sr[3] as int),
          reason: 'requested before it completed');

      // The sink ends it (limit, stop, unwritable): the plan goes back.
      sink.keep = false;
      await src.step();
      expect(src.capturing, isFalse);
      expect(sink.ended.single.$1, 'sink ended');
      expect(sink.ended.single.$2['records'], greaterThan(0));
      expect(await framesPerStep(src), base,
          reason: 'extra reads gone, no reconnect');

      // A new request: a second, separate capture.
      sink
        ..keep = true
        ..requested = true;
      clock.advance(const Duration(seconds: 2));
      await src.step();
      expect(sink.begun, hasLength(2));
      expect(src.capturing, isTrue);
    });

    test('a refused begin captures nothing and keeps the normal plan',
        () async {
      final sink = FakeCaptureSink()
        ..requested = true
        ..accept = false;
      LaunchCapture.sink = sink;
      final (src, _, _) = await rig(drive: false);
      final base = await framesPerStep(src);
      expect(src.capturing, isFalse);
      expect(sink.records, isEmpty);
      expect(await framesPerStep(src), base);
    });

    test('the link stops: the capture ends with that reason', () async {
      final sink = FakeCaptureSink()..requested = true;
      LaunchCapture.sink = sink;
      final (src, _, _) = await rig(drive: false);
      await src.step();
      expect(src.capturing, isTrue);
      src.stop();
      expect(src.capturing, isFalse);
      expect(sink.ended.single.$1, 'stopped');
    });

    for (final what in ['a stop', 'a sink replacement']) {
      test(
          '$what while the header is being read: no capture starts and the '
          'request is not consumed', () async {
        final sink = FakeCaptureSink();
        LaunchCapture.sink = sink;
        final (src, _, clock) = await rig(drive: false);
        await src.step();
        sink.requested = true;
        clock.advance(const Duration(seconds: 2));
        final hold = Completer<void>();
        lastLink.gate = hold;
        final step = src.step(); // the header read is the first exchange
        await Future<void>.delayed(Duration.zero);
        if (what == 'a stop') {
          src.stop();
        } else {
          LaunchCapture.sink = FakeCaptureSink();
        }
        hold.complete();
        await step;
        expect(src.capturing, isFalse);
        expect(sink.begun, isEmpty);
        expect(sink.requested, isTrue);
      });
    }

    test(
        'the monotonic time is taken with the snapshot, not after the mask '
        'reads; pms reports the whole previous step', () async {
      final sink = FakeCaptureSink();
      LaunchCapture.sink = sink;
      final (src, _, clock) = await rig(drive: false);
      await src.step();
      sink.requested = true;
      clock.advance(const Duration(seconds: 2));
      // Every exchange takes 5 ms of (fake) time: mask cycles take longer.
      lastLink.onRead = () => clock.advance(const Duration(milliseconds: 5));
      for (var i = 0; i < 25; i++) {
        await src.step();
      }
      final recs = sink.records;
      expect(recs.length, greaterThan(20));
      final t0 = (recs.first['t']! as int) - (recs.first['m']! as int);
      for (final r in recs) {
        expect((r['t']! as int) - (r['m']! as int), t0,
            reason: 'm and t refer to the same instant (cycle ${r['c']})');
      }
      final pms = [for (final r in recs.skip(1)) r['pms']! as int];
      final cms = [for (final r in recs) r['cms']! as int];
      expect(pms.reduce((a, b) => a > b ? a : b),
          greaterThan(cms.reduce((a, b) => a > b ? a : b)),
          reason: 'mask cycles show in the full step time');
    });

    test('the sink gives its reason for ending', () async {
      final sink = FakeCaptureSink()..requested = true;
      LaunchCapture.sink = sink;
      final (src, _, _) = await rig(drive: false);
      await src.step();
      sink
        ..keep = false
        ..stopReason = 'size limit';
      await src.step();
      expect(sink.ended.single.$1, 'size limit');
      final link = sink.ended.single.$2['link']! as Map;
      expect(link['transactions'], greaterThan(0));
      expect(link['transactions'], lessThan(lastLink.writes),
          reason: 'deltas over the capture, not lifetime totals');
    });

    test('the sink is removed mid-capture: it ends', () async {
      final sink = FakeCaptureSink()..requested = true;
      LaunchCapture.sink = sink;
      final (src, _, _) = await rig(drive: false);
      await src.step();
      LaunchCapture.sink = null;
      await src.step();
      expect(src.capturing, isFalse);
      expect(sink.ended.single.$1, 'sink removed');
    });
  });

  group('drive modes through the source (simulated controller)', () {
    Future<(ExcarBusSource, FakeClock, DriveModeService)> modesRig(
        {bool tuning = true, bool accept = true}) async {
      final (src, _, clock) = await rig(drive: false, tuning: tuning);
      lastTarget
        ..acceptTuningWrites = accept
        ..setU16(lastTable['DISignal'].addr, 0x002D) // park brake on
        ..setU16(lastTable['ThrottleDI'].addr, 0); // throttle switch off
      for (var i = 0; i < 25; i++) {
        await src.step(); // the motor seen still for more than 2 s
        clock.advance(const Duration(milliseconds: 100));
      }
      final store = MemoryTuningBaselineStore(durable: true);
      return (src, clock, DriveModeService(src, store, clock: clock.now));
    }

    int i16(int addr) {
      final u = lastTarget.u16(addr);
      return u >= 0x8000 ? u - 0x10000 : u;
    }

    test('the simulated controller matches the pinned profile', () async {
      final (src, _, _) = await modesRig();
      expect(src.session!.key, kOwnerControllerProfile.key);
    });

    test('a read-only build (the default): shown, never written', () async {
      final (src, _, svc) = await modesRig(tuning: false);
      expect(src.writeUnavailable(src.session!), contains('read-only'));
      final s = await svc.refresh();
      expect((s as DriveModeUnavailable).mode, DriveMode.standard);
      await svc.apply(DriveMode.sport);
      expect(lastTarget.tuningWritesSeen, isEmpty);
      expect(lastTarget.forbiddenSeen, isEmpty);
    });

    test(
        'writes built in: Sport then Ludicrous then Standard, each written to '
        'RAM in a safe order, read back and verified', () async {
      final (src, _, svc) = await modesRig();
      expect(src.writeUnavailable(src.session!), isNull);
      await svc.refresh();
      final s = await svc.apply(DriveMode.sport);
      expect((s as DriveModeVerified).mode, DriveMode.sport);
      expect(i16(throMap1.addr), 3000);
      expect(i16(throMap.addr), 6000);
      expect(i16(spdRefLowAccTime.addr), 1500);
      expect(i16(fwdSpeedLimit.addr), 6271);
      final l = await svc.apply(DriveMode.ludicrous);
      expect((l as DriveModeVerified).mode, DriveMode.ludicrous);
      final t = await svc.apply(DriveMode.standard);
      expect((t as DriveModeVerified).mode, DriveMode.standard);
      expect(i16(throMap1.addr), 1000);
      expect(i16(fwdSpeedLimit.addr), 5341);
      var map1 = 1000, map = 3500;
      for (final w in lastTarget.tuningWritesSeen) {
        if (w.target == throMap1) map1 = w.raw;
        if (w.target == throMap) map = w.raw;
        expect(map1, lessThanOrEqualTo(map), reason: 'after $w');
      }
      expect(lastTarget.forbiddenSeen, isEmpty);
      expect(lastTarget.u16(lastTable['InterfaceParameterRetain'].addr), 0);
    });

    test('park brake off, or the throttle switch on: nothing written',
        () async {
      for (final (v, val, why) in [
        ('DISignal', 0x402D, 'park brake is off'),
        ('ThrottleDI', 1, 'throttle switch is on'),
      ]) {
        final (_, _, svc) = await modesRig();
        lastTarget.setU16(lastTable[v].addr, val);
        await svc.refresh();
        final s = await svc.apply(DriveMode.sport);
        expect((s as DriveModeVerified).note, contains(why));
        expect(lastTarget.tuningWritesSeen, isEmpty);
      }
    });

    test('a firmware that refuses the write (INVCMD): nothing changes',
        () async {
      final (_, _, svc) = await modesRig(accept: false);
      await svc.refresh();
      final s = await svc.apply(DriveMode.sport);
      expect((s as DriveModeVerified).mode, DriveMode.standard);
      expect(s.note, contains('refused'));
      expect(i16(throMap.addr), 3500);
    });

    test('a session from before a reconnect is refused everywhere', () async {
      final (src, _, _) = await modesRig();
      final old = src.session!;
      await src.connect();
      expect(src.session!.generation, isNot(old.generation));
      await expectLater(src.read(old), throwsA(isA<TuningSessionLost>()));
      final w =
          await src.write(old, TuningParam.throMap, 6000, guard: (_) => null);
      expect(w.result, TuningWriteResult.sessionLost);
      expect(lastTarget.tuningWritesSeen, isEmpty);
    });

    test(
        'the in-slot check reads the controller itself: park brake released '
        'after the pre-check stops the frame', () async {
      final (src, _, _) = await modesRig();
      final s = src.session!;
      expect((await src.read(s)).interlock.refusal, isNull);
      lastTarget.setU16(lastTable['DISignal'].addr, 0x402D);
      final w = await src.write(s, TuningParam.throMap, 6000,
          guard: (i) => i.refusal);
      expect(w.result, TuningWriteResult.interlocked);
      expect(w.detail, contains('park brake'));
      expect(lastTarget.tuningWritesSeen, isEmpty);
    });

    test(
        'the dispatch deadline itself: samples that pass the guard but age '
        'past one poll cycle before dispatch send nothing', () async {
      final (src, clock, _) = await modesRig();
      final s = src.session!;
      final w = await src.write(s, TuningParam.throMap, 6000, guard: (i) {
        expect(i.refusal, isNull, reason: 'fresh when judged');
        clock.advance(const Duration(milliseconds: 150)); // then it ages
        return null;
      });
      expect(w.result, TuningWriteResult.interlocked);
      expect(w.detail, contains('before dispatch'));
      expect(lastTarget.tuningWritesSeen, isEmpty);
    });

    test('interlock reads slower than one poll cycle: refused, nothing sent',
        () async {
      final (src, clock, _) = await modesRig();
      final s = src.session!;
      lastLink.onRead = () => clock.advance(const Duration(milliseconds: 40));
      final w = await src.write(s, TuningParam.throMap, 6000,
          guard: (i) => i.refusal);
      lastLink.onRead = null;
      expect(w.result, TuningWriteResult.interlocked);
      expect(w.detail, contains('older than one poll cycle'));
      expect(lastTarget.tuningWritesSeen, isEmpty);
    });

    test(
        'the probe through the source: neutral -> ThroMap 3600 in RAM and '
        'back to 3500; forward selected -> refused, nothing sent', () async {
      final (src, clock, _) = await modesRig();
      final svc = DriveModeService(
          src, MemoryTuningBaselineStore(durable: true),
          probeTest: true, clock: clock.now);
      await svc.refresh();
      lastTarget.setU16(lastTable['FwdDI'].addr, 1);
      for (var i = 0; i < 3; i++) {
        await src.step();
        clock.advance(const Duration(milliseconds: 100));
      }
      final refused = await svc.applyProbe(svc.sessionToken!);
      expect((refused as DriveModeVerified).note, contains('not neutral'));
      expect(lastTarget.tuningWritesSeen, isEmpty);
      lastTarget
        ..setU16(lastTable['FwdDI'].addr, 0)
        ..setU16(lastTable['RevDI'].addr, 0);
      for (var i = 0; i < 3; i++) {
        await src.step();
        clock.advance(const Duration(milliseconds: 100));
      }
      final p = await svc.applyProbe(svc.sessionToken!);
      expect(p, isA<DriveModeProbe>());
      expect(i16(throMap.addr), 3600);
      expect(lastTarget.tuningWritesSeen.single.raw, 3600);
      final r = await svc.restoreProbe(svc.sessionToken!);
      expect((r as DriveModeVerified).mode, DriveMode.standard);
      expect(i16(throMap.addr), 3500);
    });

    test('session tokens differ per connection and are not guessable',
        () async {
      final (src, _, _) = await modesRig();
      final a = src.session!.token;
      await src.connect();
      final b = src.session!.token;
      expect(a, isNot(b));
      expect(a.length, greaterThanOrEqualTo(16));
    });

    test(
        'a multi-frame mode change keeps its own standstill evidence: Chill '
        '(three frames) on a slow link with no polls in between', () async {
      final (src, clock, svc) = await modesRig();
      await svc.refresh();
      // About 20 ms per exchange, as on the cart: the in-slot reads fit one
      // poll cycle, and the field log (2026-11-26 18:53) shows Chill frames
      // about 690 ms apart, the third refused 'not stopped long enough'.
      lastLink.onRead = () => clock.advance(const Duration(milliseconds: 20));
      final s = await svc.apply(DriveMode.chill);
      lastLink.onRead = null;
      expect(s, isA<DriveModeVerified>(), reason: '$s');
      expect((s as DriveModeVerified).mode, DriveMode.chill, reason: s.note);
      expect(lastTarget.tuningWritesSeen, hasLength(3));
    });

    test(
        'a multi-frame mode change with the poller running alongside (as on '
        'the cart): Chill verified', () async {
      final (src, clock, svc) = await modesRig();
      await svc.refresh();
      lastLink.onRead = () => clock.advance(const Duration(milliseconds: 20));
      var done = false;
      final polling = () async {
        while (!done) {
          await src.step();
        }
      }();
      final s = await svc.apply(DriveMode.chill);
      done = true;
      await polling;
      lastLink.onRead = null;
      expect(s, isA<DriveModeVerified>(), reason: '$s');
      expect((s as DriveModeVerified).mode, DriveMode.chill, reason: s.note);
    });

    test(
        'the read keeps its early interlock observation: brake off during '
        'the first interlock read, back on before the last', () async {
      final (src, _, _) = await modesRig();
      final ses = src.session!;
      final park = lastTable['DISignal'].addr;
      var n = 0;
      lastTarget.setU16(park, 0x402D); // released for the early read
      lastLink.onRead = () {
        if (++n == 2) lastTarget.setU16(park, 0x002D); // on after it
      };
      final snap = await src.read(ses);
      lastLink.onRead = null;
      expect(snap.earlier, hasLength(1));
      expect(snap.earlier.single.parkBrake, isFalse);
      expect(snap.interlock.parkBrake, isTrue);
      expect(judgeAll(snap, (i) => i.refusal), 'the park brake is off');
    });

    test(
        'the pedal offset through the source: ThroOffset 0 -> 400 at 0x08FA '
        'in RAM, the mode settings untouched, then back to 0', () async {
      final (src, clock, _) = await modesRig();
      lastTarget
        ..setU16(lastTable['FwdDI'].addr, 0)
        ..setU16(lastTable['RevDI'].addr, 0);
      for (var i = 0; i < 3; i++) {
        await src.step();
        clock.advance(const Duration(milliseconds: 100));
      }
      final svc = DriveModeService(
          src, MemoryTuningBaselineStore(durable: true),
          probeTest: true, clock: clock.now);
      await svc.refresh();
      final tok = svc.sessionToken!;
      final on = await svc.pedalOffsetCommand(tok,
          on: true, generation: svc.operationGeneration);
      expect((on.state as DriveModeVerified).note, 'pedal offset 4 %');
      expect(i16(lastTable['ThroOffset'].addr), 400);
      expect(lastTarget.tuningWritesSeen.single.target.addr, 0x08FA);
      expect(i16(throMap.addr), 3500);
      final off = await svc.pedalOffsetCommand(tok,
          on: false, generation: svc.operationGeneration);
      expect(off.state, isA<DriveModeVerified>());
      expect(i16(lastTable['ThroOffset'].addr), 0);
      expect(lastTarget.forbiddenSeen, isEmpty);
    });

    test('a gap in the motor samples restarts the standstill time', () async {
      final (src, clock, _) = await modesRig();
      final s = src.session!;
      expect((await src.read(s)).interlock.stillFor,
          greaterThan(const Duration(seconds: 2)));
      clock.advance(const Duration(seconds: 3)); // nothing seen meanwhile
      final il = (await src.read(s)).interlock;
      expect(il.stillFor, Duration.zero);
      expect(il.refusal, startsWith('not stopped long enough'));
      expect(il.refusal, contains('gap in the motor samples'));
    });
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

/// A [LaunchCaptureSink] that records the lifecycle calls.
class FakeCaptureSink implements LaunchCaptureSink {
  @override
  bool requested = false;
  bool accept = true;
  bool keep = true;
  @override
  String? stopReason;
  final begun = <Map<String, Object?>>[];
  final records = <Map<String, Object?>>[];
  final ended = <(String, Map<String, Object?>)>[];

  @override
  bool begin(Map<String, Object?> header) {
    if (!accept) return false;
    requested = false;
    begun.add(header);
    return true;
  }

  @override
  bool record(Map<String, Object?> record) {
    records.add(record);
    return keep;
  }

  @override
  void end(String reason, Map<String, Object?> summary) =>
      ended.add((reason, summary));
}
