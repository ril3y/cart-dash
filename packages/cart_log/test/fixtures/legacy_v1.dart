import 'dart:math' as math;

import 'package:cart_log/cart_log.dart';

/// Sessions as v1 recorded them (before the pack data model): the
/// charger's own keys for a charge, the controller's `pack.*` for a trip.
/// Built from code so the samples are exact; `legacy_v1_metrics.json`
/// holds what the v1 analyzers made of them (captured with the v1 code,
/// commit db6af96).
final t0 = DateTime.utc(2026, 10, 20, 21);

DateTime _at(num s) => t0.add(Duration(milliseconds: (s * 1000).round()));

/// A 5 h Lester charge: bulk at ~25 A tapering, absorb, finish, equalize,
/// with the controller awake for the first 10 minutes.
({SessionRecord session, Map<String, List<SamplePoint>> samples})
    legacyCharge() {
  const end = 5 * 3600;
  final s = <String, List<SamplePoint>>{};
  void add(String k, num t, {double? v, String? text}) =>
      (s[k] ??= []).add(SamplePoint(_at(t), value: v, text: text));
  var ah = 0.0;
  double? lastA;
  for (var t = 0; t <= end; t += 5) {
    final h = t / 3600;
    final a = h < 2.5
        ? 25 - 2 * h
        : h < 4
            ? 20 * math.exp(-(h - 2.5) * 2)
            : 2.8;
    final v = 50.5 + 9 * (1 - math.exp(-h * 1.2)) + (h >= 4 ? 1.5 : 0);
    if (lastA != null) ah += (a + lastA) / 2 * 5 / 3600;
    lastA = a;
    add('charger.amps', t, v: a);
    add('charger.volts', t, v: v);
    if (t % 60 == 0) {
      add('charger.amp_hours', t, v: (ah * 10).round() / 10);
      add('charger.soc_pct', t, v: math.min(100, 30 + h * 15).roundToDouble());
      add('charger.ac_volts', t, v: 238 + (t ~/ 60 % 5).toDouble());
      add('charger.battery_temp_c', t, v: 21 + h);
      add('charger.charging', t, v: 1);
      add('charger.ac_present', t, v: 1);
    }
    if (t <= 600 && t % 5 == 0) {
      add('pack.voltage', t, v: v - .3);
      add('pack.current', t, v: 1.2);
      add('pack.soc_pct', t, v: 87.5);
    }
  }
  for (final (t, stage) in const [
    (0, 'bulk'),
    (9000, 'absorb'),
    (12600, 'finish'),
    (14400, 'equalize'),
  ]) {
    add('charger.stage', t, text: stage);
  }
  return (
    session: SessionRecord(
        id: 1,
        type: SessionTypes.charge,
        sim: false,
        startedAt: _at(0),
        lastSeenAt: _at(end),
        endedAt: _at(end),
        startKnown: true,
        startSoc: 30,
        source: 'charger.live'),
    samples: s,
  );
}

/// A 20 minute drive: the controller's pack.* (draw positive, regen
/// negative) at 1 Hz, with throttle steps for the resistance estimate,
/// odometer, GPS, temperatures and the dash's estimate.
({SessionRecord session, Map<String, List<SamplePoint>> samples}) legacyTrip() {
  const end = 1200;
  final s = <String, List<SamplePoint>>{};
  void add(String k, num t, double v) =>
      (s[k] ??= []).add(SamplePoint(_at(t), value: v));
  var km = 1032.0;
  for (var t = 0; t <= end; t++) {
    final phase = t % 60;
    final a = (t < 10 || t > end - 10
            ? 1.5
            : phase < 20
                ? 120
                : phase < 40
                    ? 60
                    : phase < 50
                        ? -40
                        : 4)
        .toDouble();
    final rest = 50.2 - t / end * .8;
    final v = rest - .022 * a;
    final mph = t < 10 || t > end - 10 ? 0.0 : (phase < 40 ? 18.0 : 9.0);
    add('pack.current', t, a);
    add('pack.voltage', t, v);
    add('drive.speed_mph', t, mph);
    km += mph * 1.609344 / 3600;
    if (t % 10 == 0) {
      add('ctrl.odometer_km', t, (km * 10).floor() / 10);
      add('ctrl.motor_temp_c', t, 30 + t / 60);
      add('ctrl.igbt_temp_c', t, 28 + t / 90);
      add('ctrl.board_temp_c', t, 27 + t / 120);
      add('gps.lat', t, 27.9 + t * 1e-5);
      add('gps.lon', t, -82.5 + t * 1e-5);
      add('pack.soc_pct', t, 87.5);
    }
    if (t % 60 == 0) add('battery.soc_pct', t, 80 - t / 120);
  }
  return (
    session: SessionRecord(
        id: 2,
        type: SessionTypes.trip,
        sim: false,
        startedAt: _at(0),
        lastSeenAt: _at(end),
        endedAt: _at(end),
        startKnown: true,
        startSoc: 80,
        source: 'excar.live'),
    samples: s,
  );
}
