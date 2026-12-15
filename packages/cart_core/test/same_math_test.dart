// "Same math, different devices" (docs/specs/2026-10-27-pack-data-model.md):
// one physical charge and one physical trip of the owner's pack, seen
// through four device sets, must come out as the same sessions, the same
// metrics and the same state of charge. The devices differ the way real
// ones do: what they measure, how often, and what they say about it.
import 'dart:async';
import 'dart:math' as math;

import 'package:cart_core/cart_core.dart';
import 'package:cart_log/cart_log.dart';
import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';

class _Store implements BatteryEstimateStore {
  _Store(this.state);
  Map<String, Object?>? state;
  @override
  Future<Map<String, Object?>?> read() async => state;
  @override
  Future<void> write(Map<String, Object?> s) async => state = s;
}

/// The owner's pack: 220 Ah flooded, half usable (1 % = 1.1 Ah), 24 cells.
const pack = PackModel();

// ---- the physics: what the pack really does --------------------------

const chargeStart = 60, chargeLen = 3 * 3600;
const chargeEnd = chargeStart + chargeLen;
const tripStart = chargeEnd + 600, tripLen = 1200;
const tripEnd = tripStart + tripLen, end = tripEnd + 60;

/// Charge current into the pack at [s] seconds into the charge: 25 A bulk
/// for 2 h, tapering to 3 A over 30 min, then 3 A.
double chargeAmps(int s) {
  final m = s / 60;
  if (m < 120) return 25;
  if (m < 150) return 25 - 22 * (m - 120) / 30;
  return 3;
}

/// Pack voltage under charge: up to 58.4 V (2.43 V/cell) at 150 min.
double chargeVolts(int s) =>
    51 + 7.4 * math.min(1, s / 9000) + .4 * math.max(0, (s - 9000) / 1800);

/// Draw (positive) at [s] seconds into the trip: throttle steps and regen.
double tripDraw(int s) {
  if (s < 10 || s > tripLen - 10) return 1.5;
  final phase = s % 60;
  return phase < 20
      ? 120
      : phase < 40
          ? 60
          : phase < 50
              ? -40
              : 4;
}

/// 22 mΩ of pack and cabling.
double tripVolts(int s, double draw) => 50.2 - s / tripLen * .8 - .022 * draw;

double tripMph(int s) =>
    s < 10 || s > tripLen - 10 ? 0 : (s % 60 < 40 ? 18 : 9);

/// What the pack really did: Ah and Wh in (charge), out and back (trip).
final truth = () {
  var ahIn = 0.0, whIn = 0.0;
  for (var s = 0; s < chargeLen; s++) {
    ahIn += chargeAmps(s) / 3600;
    whIn += chargeAmps(s) * chargeVolts(s) / 3600;
  }
  var ahOut = 0.0, ahRegen = 0.0, whOut = 0.0, whRegen = 0.0;
  for (var s = 0; s < tripLen; s++) {
    final a = tripDraw(s), v = tripVolts(s, a);
    if (a >= 0) {
      ahOut += a / 3600;
      whOut += a * v / 3600;
    } else {
      ahRegen -= a / 3600;
      whRegen -= a * v / 3600;
    }
  }
  return (
    ahIn: ahIn,
    whIn: whIn,
    ahOut: ahOut,
    ahRegen: ahRegen,
    whOut: whOut,
    whRegen: whRegen
  );
}();

// ---- the devices ------------------------------------------------------

/// One device set: who measures the pack, and what else is there.
class Rig {
  Rig(this.name,
      {this.lester = false,
      this.bms = false,
      this.shunt = false,
      this.controllerAwakeOnCharge = false});
  final String name;

  /// The Lester: charge curve every 5 s, stages, its own Ah counter and
  /// minutes, plugged/charging flags.
  final bool lester;

  /// A BMS inside the pack: V, A and a measured SOC every second.
  final bool bms;

  /// A shunt: V and A every second, nothing else.
  final bool shunt;

  /// The controller stays awake on the charger and measures the charge
  /// current (the owner's EXCAR sleeps).
  final bool controllerAwakeOnCharge;

  @override
  String toString() => name;
}

final rigs = [
  Rig('controller + Lester', lester: true),
  Rig('BMS only (no charger data, controller asleep on charge)', bms: true),
  Rig('shunt + a dumb charger', shunt: true),
  Rig('controller only', controllerAwakeOnCharge: true),
];

/// Runs the whole day through [rig]: returns the stored sessions with
/// their metrics, and the estimate at points of interest.
({
  List<(SessionRecord, Map<String, double>)> charges,
  List<(SessionRecord, Map<String, double>)> trips,
  double socMidCharge,
  double socAfterCharge,
  double socAfterTrip,
}) run(Rig rig) {
  late ({
    List<(SessionRecord, Map<String, double>)> charges,
    List<(SessionRecord, Map<String, double>)> trips,
    double socMidCharge,
    double socAfterCharge,
    double socAfterTrip,
  }) out;
  fakeAsync((async) {
    final t0 = DateTime(2026, 11, 6, 18);
    final now = async.getClock(t0).now;
    final bus = VehicleBus();
    final w = bus.claimWriter();
    final bmsDev = PushedPackAdapter(PackRole.bms);
    final shuntDev = PushedPackAdapter(PackRole.shunt);
    final fusion = PackFusion(
        bus: bus,
        writer: w,
        adapters: [
          bmsDev,
          shuntDev,
          LesterPackAdapter(),
          ControllerPackAdapter()
        ],
        clock: now)
      ..start();
    final est = BatteryEstimator(
        bus: bus,
        writer: w,
        pack: pack,
        clock: now,
        // Seen at 55 % an hour ago (the last run's save).
        store: _Store({
          'v': 1,
          'at': t0.subtract(const Duration(hours: 1)).toIso8601String(),
          'soc': 55.0,
          'ahSinceFull': 45 * pack.ahPerPct,
          'anchor': 'rest_voltage',
        }));
    unawaited(est.start());
    final store = MemoryLogStore();
    final rec = Recorder(store, clock: now)..attach(bus);
    // As CartCore does: values past their key's max age go stale.
    final sweep = Timer.periodic(
        const Duration(milliseconds: 250), (_) => w.sweepStale(now()));

    void put(String k, Object? v, String source) =>
        w.put(k, v, quality: SignalQuality.live, source: source, at: now());
    void ctrl(String k, Object? v) => put(k, v, 'excar.live');
    void lester(String k, Object? v) => put(k, v, 'charger.live');

    // The truth's SOC on the dash's scale, as a BMS measures it.
    var bmsSoc = 55.0;
    double? socMid, socCharged;
    var odo = 1032.0;

    for (var t = 0; t < end; t++) {
      final charging = t >= chargeStart && t < chargeEnd;
      final driving = t >= tripStart && t < tripEnd;
      final plugged = t < tripStart - 60;
      final cs = t - chargeStart, ts = t - tripStart;
      // Into the pack, + charge, − draw.
      final amps = charging
          ? chargeAmps(cs)
          : driving
              ? -tripDraw(ts)
              : 0.0;
      final volts = charging
          ? chargeVolts(cs)
          : driving
              ? tripVolts(ts, -amps)
              : (t < chargeStart ? 50.2 : 50.6);

      // The BMS's SOC: coulomb counted (it knows its own efficiency) and
      // pinned at 100 once the charge has tapered, like a charger that
      // completes and the dash's taper rule. (The Lester finishes in its
      // finish stage, then goes idle with AC still there.)
      bmsSoc += amps * (amps > 0 ? .85 : 1) / 3600 / pack.ahPerPct;
      bmsSoc = math.min(bmsSoc, charging && cs < 155 * 60 ? 99 : 100);
      if (charging && cs >= 155 * 60) bmsSoc = 100;

      // The controller: awake while driving (and on the charger if it
      // stays awake), 1 s readings; asleep it is silent (ctrl.link off).
      // The key goes off at the end of the drive: KSI low for a few
      // seconds, then the controller falls silent.
      final keyOff = t >= tripEnd && t < tripEnd + 10;
      final awake = driving ||
          keyOff ||
          (rig.controllerAwakeOnCharge &&
              t >= chargeStart - 30 &&
              t < chargeEnd + 30);
      if (awake) {
        ctrl(Keys.ctrlLink, 'connected');
        ctrl(Keys.ctrlKsiVoltage, driving ? 50.0 : 0.0);
        ctrl(Keys.packVoltage, volts);
        ctrl(Keys.packCurrent, amps == 0 ? 0.0 : -amps);
        ctrl(Keys.packSocPct, 87.5); // the EXCAR's stuck BDI
        ctrl(Keys.speedMph, driving ? tripMph(ts) : 0.0);
        ctrl(Keys.motorRpm, driving ? tripMph(ts) * 150 : 0.0);
        if (driving) {
          odo += tripMph(ts) * 1.609344 / 3600;
          ctrl(Keys.ctrlOdometerKm, (odo * 10).floor() / 10);
        }
      } else if (bus.latest(Keys.ctrlLink)?.value != 'off') {
        ctrl(Keys.ctrlLink, 'off');
        w.markStale(source: 'excar.live');
      }

      if (rig.lester && t % 5 == 0 && t < tripStart) {
        final on = charging;
        lester(Keys.chargerAcPresent, plugged);
        lester(Keys.chargerCharging, on);
        lester(Keys.chargerVolts, volts);
        lester(Keys.chargerAmps, on ? amps : 0.0);
        if (on) {
          final ah = truthAh(cs);
          lester(Keys.chargerAmpHours, (ah * 10).floor() / 10);
          lester(Keys.chargerMinutesCharging, cs / 60);
          lester(
              Keys.chargerStage,
              cs < 120 * 60
                  ? 'bulk'
                  : cs < 150 * 60
                      ? 'absorb'
                      : 'finish');
        } else {
          lester(Keys.chargerStage, 'idle');
          lester(Keys.chargerMinutesCharging, null);
        }
      }
      if (rig.bms) {
        bmsDev.push(PackReading(
            at: now(),
            source: 'bms.test',
            voltage: volts,
            current: amps,
            soc: (bmsSoc * 10).round() / 10,
            socKind: SocKind.measured,
            tempsC: const [24]));
      }
      if (rig.shunt) {
        shuntDev.push(PackReading(
            at: now(), source: 'shunt.test', voltage: volts, current: amps));
      }
      async.elapse(const Duration(seconds: 1));
      if (t == chargeStart + 60 * 60) socMid = est.soc;
      if (t == tripStart - 1) socCharged = est.soc;
    }
    sweep.cancel();
    rec.dispose();
    unawaited(est.stop());
    unawaited(fusion.stop());
    async.flushMicrotasks();
    List<(SessionRecord, Map<String, double>)> of(String type) => [
          for (final s in store.sessions(type, sim: false).reversed)
            (s, store.metrics(s.id!))
        ];
    out = (
      charges: of(SessionTypes.charge),
      trips: of(SessionTypes.trip),
      socMidCharge: socMid!,
      socAfterCharge: socCharged!,
      socAfterTrip: est.soc!,
    );
  });
  return out;
}

/// Ah into the pack [s] seconds into the charge (what a counter shows).
double truthAh(int s) {
  var ah = 0.0;
  for (var i = 0; i < s; i++) {
    ah += chargeAmps(i) / 3600;
  }
  return ah;
}

void main() {
  final results = {for (final r in rigs) r: run(r)};

  for (final rig in rigs) {
    group('$rig', () {
      final r = results[rig]!;

      test('one charge: Ah and Wh in, duration, end volts', () {
        expect(r.charges, hasLength(1));
        final (s, m) = r.charges.single;
        expect(s.endReason, isNot(EndReasons.lost));
        expect(s.duration.inSeconds, closeTo(chargeLen, 60));
        expect(chargeAhIn(m), closeTo(truth.ahIn, truth.ahIn * .02));
        expect(m[ChargeMetrics.whIn], closeTo(truth.whIn, truth.whIn * .02));
        expect(m[ChargeMetrics.peakA], closeTo(25, .01));
        expect(m[ChargeMetrics.endV], closeTo(chargeVolts(chargeLen), .2));
        expect(m[ChargeMetrics.socEnd], 100);
      });

      test('one trip: energy, regen, sag, resistance', () {
        expect(r.trips, hasLength(1));
        final (s, m) = r.trips.single;
        expect(s.duration.inSeconds, closeTo(tripLen, 10));
        expect(m[TripMetrics.whOut], closeTo(truth.whOut, truth.whOut * .02));
        expect(m[TripMetrics.whRegen],
            closeTo(truth.whRegen, truth.whRegen * .03));
        expect(m[TripMetrics.ahOut], closeTo(truth.ahOut, truth.ahOut * .02));
        expect(m[TripMetrics.peakA], 120);
        expect(m[TripMetrics.peakRegenA], 40);
        expect(m[TripMetrics.minVLoad], closeTo(tripVolts(tripLen, 120), .3));
        expect(m[TripMetrics.rPackMohm], closeTo(22, 2));
        expect(m[TripMetrics.distanceM], greaterThan(5000));
      });

      test('the state of charge', () {
        // 1 h of 25 A at 85 % = 19.3 Ah = 17.6 % on the 1.1 Ah scale.
        expect(r.socMidCharge, closeTo(55 + 25 * .85 / 1.1, 1));
        expect(r.socAfterCharge, 100);
        final drop = (truth.ahOut - truth.ahRegen) / pack.ahPerPct;
        expect(r.socAfterTrip, closeTo(100 - drop, .5));
      });
    });
  }

  test('every device set agrees with every other', () {
    final first = results[rigs.first]!;
    final (_, c0) = first.charges.single;
    final (_, t0) = first.trips.single;
    for (final rig in rigs.skip(1)) {
      final r = results[rig]!;
      final (_, c) = r.charges.single;
      final (_, t) = r.trips.single;
      expect(chargeAhIn(c), closeTo(chargeAhIn(c0)!, 1), reason: '$rig');
      expect(t[TripMetrics.whNet], closeTo(t0[TripMetrics.whNet]!, 15),
          reason: '$rig');
      expect(r.socAfterTrip, closeTo(first.socAfterTrip, .5), reason: '$rig');
    }
  });
}
