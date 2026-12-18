import 'dart:math' as math;

import 'package:vehicle_bus/vehicle_bus.dart';

import 'charge_summary.dart' show SessionAnalyzer;
import 'legacy.dart';
import 'model.dart';
import 'trip_detector.dart';

/// Metric names of a trip summary. Absent = its source was not recorded
/// (see [TripCapabilities]), never zero.
abstract final class TripMetrics {
  static const durationS = 'duration_s';
  static const distanceM = 'distance_m';

  /// 1 = controller odometer, 2 = GPS ([TripDistance.source]).
  static const distanceSource = 'distance_src';

  /// Seconds at 1 mph or more.
  static const movingS = 'moving_s';
  static const avgMph = 'avg_mph';
  static const maxMph = 'max_mph';

  /// Energy drawn (current > 0), put back by regen (current < 0), and the
  /// difference.
  static const whOut = 'wh_out';
  static const whRegen = 'wh_regen';
  static const whNet = 'wh_net';
  static const whPerMi = 'wh_per_mi';
  static const ahOut = 'ah_out';
  static const ahRegen = 'ah_regen';

  /// Highest draw; strongest regen (as a positive number).
  static const peakA = 'peak_a';
  static const peakRegenA = 'peak_regen_a';

  /// Lowest pack voltage while drawing at least [TripAnalyzer.loadAmps]:
  /// the sag.
  static const minVLoad = 'min_v_load';

  /// Pack voltage at rest (|current| under [TripAnalyzer.restAmps]) at the
  /// start and the end.
  static const vRestStart = 'v_rest_start';
  static const vRestEnd = 'v_rest_end';
  static const socStart = 'soc_start';
  static const socEnd = 'soc_end';

  /// Pack (+ cabling) resistance estimate in mΩ, and how many current steps
  /// it is the median of. An estimate: see [TripAnalyzer.resistance].
  static const rPackMohm = 'r_pack_mohm';
  static const rSteps = 'r_steps';
  static const motorTempMax = 'motor_temp_max';
  static const ctrlTempMax = 'ctrl_temp_max';
  static const boardTempMax = 'board_temp_max';
}

const double _mPerMile = 1609.344;

/// Sums up a trip from the pack model (`battery.*`: whatever measures the
/// pack, a controller, a BMS or a shunt) and the motion and controller
/// keys. Pure. Draw is −`battery.current`.
///
/// **Energy** is V × A over time with each recorded value held until its
/// next sample (the recorder writes a value again once it moves past its
/// deadband, so the held value is what the pack was doing), on the merged
/// time line of volts and amps. Intervals longer than [maxGap] are no data
/// (the link was down), not a flat line. Draw and regen are summed apart.
class TripAnalyzer implements SessionAnalyzer {
  const TripAnalyzer({
    this.maxGap = const Duration(seconds: 30),
    this.loadAmps = 20,
    this.restAmps = 5,
    this.stepAmps = 30,
    this.stepWithin = const Duration(seconds: 2),
    this.minSteps = 5,
    this.legacy = const LegacyPackMap(),
  });

  /// Reads trips recorded before `battery.*` (v1: the controller's
  /// `pack.*`, with the profile's sign).
  final LegacyPackMap legacy;

  final Duration maxGap;
  final double loadAmps;
  final double restAmps;

  /// A current step for the resistance estimate: at least [stepAmps]
  /// between two paired readings at most [stepWithin] apart.
  final double stepAmps;
  final Duration stepWithin;

  /// Fewer steps than this: no resistance estimate.
  final int minSteps;

  @override
  String get type => SessionTypes.trip;

  @override
  int get version => 1;

  @override
  List<String> get inputs => LegacyPackMap.withSources(type, const [
        Keys.speedMph,
        Keys.batteryVoltage,
        Keys.batteryCurrent,
        Keys.batterySocPct,
        Keys.ctrlMotorTempC,
        Keys.ctrlIgbtTempC,
        Keys.ctrlBoardTempC,
        Keys.ctrlOdometerKm,
        Keys.gpsLat,
        Keys.gpsLon,
      ]);

  /// When [TripMetrics.minVLoad] was reached: the earliest paired reading
  /// with the lowest voltage at a draw of at least [loadAmps], by the same
  /// pairing as [summarize], and the recording part it is in (a part's
  /// readings never pair with another's: the clock may have been reset
  /// between them). Null when no reading was under load.
  ({DateTime at, int part})? minVLoadAt(
      Map<String, List<SamplePoint>> recorded) {
    final samples = legacy.resolve(type, recorded);
    List<SamplePoint> nums(String k) => [
          for (final p in samples[k] ?? const <SamplePoint>[])
            if (p.value != null) p,
        ];
    final volts = nums(Keys.batteryVoltage);
    final amps = [
      for (final p in nums(Keys.batteryCurrent)) p.withValue(-p.value!),
    ];
    if (volts.isEmpty || amps.isEmpty) return null;
    (DateTime, double, int)? best;
    for (final MapEntry(key: n, value: part)
        in byPart({'v': volts, 'a': amps}).entries) {
      for (final (at, v, a) in paired(part['v']!, part['a']!)) {
        if (a < loadAmps) continue;
        if (best == null ||
            v < best.$2 ||
            (v == best.$2 && best.$3 == n && at.isBefore(best.$1))) {
          best = (at, v, n);
        }
      }
    }
    return best == null ? null : (at: best.$1, part: best.$3);
  }

  @override
  Map<String, double> summarize(
    SessionRecord session,
    Map<String, List<SamplePoint>> recorded,
  ) {
    final samples = legacy.resolve(type, recorded);
    final end = session.endedAt ?? session.lastSeenAt;
    List<SamplePoint> nums(String k) => [
          for (final p in samples[k] ?? const <SamplePoint>[])
            if (p.value != null) p,
        ];
    final volts = nums(Keys.batteryVoltage);
    // Draw positive, regen negative, for the sums below.
    final amps = [
      for (final p in nums(Keys.batteryCurrent)) p.withValue(-p.value!),
    ];
    final speed = nums(Keys.speedMph);
    // Each part of the session (a run, a clock era) on its own: nothing is
    // held from one into the next. [to]: where the part ends.
    final ends = partEnds(samples, end);
    List<R> perPart<R>(Map<String, List<SamplePoint>> series,
            R Function(Map<String, List<SamplePoint>> part, DateTime to) f) =>
        [
          for (final e in byPart(series).entries) f(e.value, ends[e.key] ?? end)
        ];
    final soc = nums(Keys.batterySocPct);
    final m = <String, double>{
      TripMetrics.durationS:
          end.difference(session.startedAt).inMilliseconds / 1000,
    };

    final d = TripDistance()..addSamples(samples);
    final meters = d.meters;
    if (meters != null) {
      m[TripMetrics.distanceM] = meters;
      m[TripMetrics.distanceSource] = d.source.toDouble();
    }
    final miles = meters == null ? null : meters / _mPerMile;

    if (speed.isNotEmpty) {
      m[TripMetrics.maxMph] = speed.map((p) => p.value!.abs()).reduce(math.max);
      final moving =
          perPart({'s': speed}, (p, to) => movingSeconds(p['s']!, to))
              .fold(0.0, (a, b) => a + b);
      m[TripMetrics.movingS] = moving;
      if (miles != null && moving >= 60) {
        m[TripMetrics.avgMph] = miles / (moving / 3600);
      }
    }

    if (amps.isNotEmpty) {
      m[TripMetrics.peakA] = math.max(
        0,
        amps.map((p) => p.value!).reduce(math.max),
      );
      m[TripMetrics.peakRegenA] = math.max(
        0,
        -amps.map((p) => p.value!).reduce(math.min),
      );
    }
    if (amps.isNotEmpty && volts.isNotEmpty) {
      final es = perPart(
          {'v': volts, 'a': amps}, (p, to) => energy(p['v']!, p['a']!, to));
      final e = (
        whOut: es.fold(0.0, (a, x) => a + x.whOut),
        whRegen: es.fold(0.0, (a, x) => a + x.whRegen),
        ahOut: es.fold(0.0, (a, x) => a + x.ahOut),
        ahRegen: es.fold(0.0, (a, x) => a + x.ahRegen),
      );
      m[TripMetrics.whOut] = e.whOut;
      m[TripMetrics.whRegen] = e.whRegen;
      m[TripMetrics.whNet] = e.whOut - e.whRegen;
      m[TripMetrics.ahOut] = e.ahOut;
      m[TripMetrics.ahRegen] = e.ahRegen;
      if (miles != null && miles >= 0.1) {
        m[TripMetrics.whPerMi] = (e.whOut - e.whRegen) / miles;
      }
      final pairsByPart =
          perPart({'v': volts, 'a': amps}, (p, _) => paired(p['v']!, p['a']!));
      final pairs = [for (final l in pairsByPart) ...l];
      final load = [
        for (final (_, v, a) in pairs)
          if (a >= loadAmps) v,
      ];
      if (load.isNotEmpty) m[TripMetrics.minVLoad] = load.reduce(math.min);
      final rest = [
        for (final (_, v, a) in pairs)
          if (a.abs() < restAmps) v,
      ];
      if (rest.isNotEmpty) {
        m[TripMetrics.vRestStart] = rest.first;
        m[TripMetrics.vRestEnd] = rest.last;
      }
      final r = resistanceOf(pairsByPart);
      if (r != null) {
        m[TripMetrics.rPackMohm] = r.ohms * 1000;
        m[TripMetrics.rSteps] = r.steps.toDouble();
      }
    }

    // The stored start may be from before the estimate was seeded: with
    // SOC samples, start and end both come from them.
    final s0 = soc.isNotEmpty ? soc.first.value : session.startSoc;
    if (s0 != null) m[TripMetrics.socStart] = s0;
    if (soc.isNotEmpty) m[TripMetrics.socEnd] = soc.last.value!;
    for (final (k, name) in const [
      (Keys.ctrlMotorTempC, TripMetrics.motorTempMax),
      (Keys.ctrlIgbtTempC, TripMetrics.ctrlTempMax),
      (Keys.ctrlBoardTempC, TripMetrics.boardTempMax),
    ]) {
      final t = nums(k);
      if (t.isNotEmpty) m[name] = t.map((p) => p.value!).reduce(math.max);
    }
    return m;
  }

  /// Seconds at 1 mph or more, each speed held until the next sample (the
  /// last until [end]); spans longer than [maxGap] are not counted.
  double movingSeconds(List<SamplePoint> speed, DateTime end) {
    final gap = maxGap.inMilliseconds / 1000;
    var s = 0.0;
    for (var i = 0; i < speed.length; i++) {
      final to = i + 1 < speed.length ? speed[i + 1].at : end;
      final dt = to.difference(speed[i].at).inMilliseconds / 1000;
      if (dt > 0 && dt <= gap && speed[i].value!.abs() >= 1) s += dt;
    }
    return s;
  }

  /// Wh and Ah drawn and regenerated: V × A held over the merged time line
  /// of [volts] and [amps] (to [end]), gaps over [maxGap] skipped.
  ({double whOut, double whRegen, double ahOut, double ahRegen}) energy(
    List<SamplePoint> volts,
    List<SamplePoint> amps,
    DateTime end,
  ) {
    final times = <DateTime>{
      for (final p in volts) p.at,
      for (final p in amps) p.at,
    }.toList()
      ..sort();
    final gap = maxGap.inMilliseconds / 1000;
    var iv = 0, ia = 0;
    double? v, a;
    var whOut = 0.0, whRegen = 0.0, ahOut = 0.0, ahRegen = 0.0;
    for (var k = 0; k < times.length; k++) {
      final t = times[k];
      while (iv < volts.length && !volts[iv].at.isAfter(t)) {
        v = volts[iv++].value;
      }
      while (ia < amps.length && !amps[ia].at.isAfter(t)) {
        a = amps[ia++].value;
      }
      final to = k + 1 < times.length ? times[k + 1] : end;
      final dt = to.difference(t).inMilliseconds / 1000;
      if (v == null || a == null || dt <= 0 || dt > gap) continue;
      final ah = a * dt / 3600;
      if (a >= 0) {
        ahOut += ah;
        whOut += v * ah;
      } else {
        ahRegen -= ah;
        whRegen -= v * ah;
      }
    }
    return (whOut: whOut, whRegen: whRegen, ahOut: ahOut, ahRegen: ahRegen);
  }

  /// (time, volts, amps) where both were recorded within half a second of
  /// each other (the controller reports both from one poll, so they share
  /// a timestamp when both moved past their deadbands).
  static List<(DateTime, double, double)> paired(
    List<SamplePoint> volts,
    List<SamplePoint> amps,
  ) {
    final out = <(DateTime, double, double)>[];
    var j = 0;
    for (final v in volts) {
      while (j < amps.length &&
          amps[j].at.isBefore(
                v.at.subtract(const Duration(milliseconds: 500)),
              )) {
        j++;
      }
      if (j < amps.length &&
          amps[j].at.difference(v.at).inMilliseconds.abs() <= 500) {
        out.add((v.at, v.value!, amps[j].value!));
      }
    }
    return out;
  }

  /// Pack resistance from current steps: for consecutive [pairs] at most
  /// [stepWithin] apart whose current changed by [stepAmps] or more,
  /// R = −ΔV / ΔI. The median of those within 5 mΩ – 1 Ω (outside that it
  /// is noise or a charger), and only with [minSteps] or more.
  ///
  /// Why steps: over a second or two the state of charge and the slow
  /// (polarisation) part of a lead-acid pack's voltage barely move, so the
  /// change in voltage is the change in current times the ohmic resistance
  /// of the pack, its cables and connections up to the controller. It is
  /// an estimate: the 1 Hz recording misses the exact instant of a step,
  /// the polarisation adds a little, and loads ahead of the controller
  /// (lights, head unit) are not in the current. Compare trips with each
  /// other (its trend), not with a datasheet.
  ({double ohms, int steps})? resistance(
    List<(DateTime, double, double)> pairs,
  ) =>
      resistanceOf([pairs]);

  /// [resistance] over several parts' pairs: steps are taken within a part,
  /// the median over all of them.
  ({double ohms, int steps})? resistanceOf(
    List<List<(DateTime, double, double)>> parts,
  ) {
    final rs = <double>[];
    for (final pairs in parts) {
      _steps(pairs, rs);
    }
    if (rs.length < minSteps) return null;
    rs.sort();
    final n = rs.length;
    final med = n.isOdd ? rs[n ~/ 2] : (rs[n ~/ 2 - 1] + rs[n ~/ 2]) / 2;
    return (ohms: med, steps: n);
  }

  void _steps(List<(DateTime, double, double)> pairs, List<double> rs) {
    for (var i = 1; i < pairs.length; i++) {
      final (t0, v0, a0) = pairs[i - 1];
      final (t1, v1, a1) = pairs[i];
      if (t1.difference(t0) > stepWithin) continue;
      final di = a1 - a0;
      if (di.abs() < stepAmps) continue;
      final r = -(v1 - v0) / di;
      if (r >= 0.005 && r <= 1.0) rs.add(r);
    }
  }
}

/// One thing a trip cannot show because a source key is missing.
class TripGap {
  const TripGap(this.id, this.text);

  /// `current`, `voltage`, `speed`, `distance`, `soc`, `temps`, `route`.
  final String id;

  /// What is missing and what it costs, for the owner.
  final String text;
}

/// Which trip figures the sources support. The app asks with "was this key
/// published" (the bus, for the trip now) or "was it recorded" (a stored
/// trip), so a controller driver without, say, pack current shows "no
/// energy" instead of a made-up zero.
abstract final class TripCapabilities {
  /// What cannot be shown, given [has] (key → available).
  static List<TripGap> gaps(bool Function(String key) has) => [
        if (!has(Keys.batteryCurrent))
          const TripGap(
            'current',
            'No pack current: no energy, regen, Wh/mi, Ah, peak current '
                'or pack resistance',
          ),
        if (!has(Keys.batteryVoltage))
          const TripGap(
            'voltage',
            'No pack voltage: no energy, Wh/mi, voltage sag or pack '
                'resistance',
          ),
        if (!has(Keys.speedMph))
          const TripGap(
              'speed', 'No speed: no moving time, average or top speed'),
        if (!has(Keys.ctrlOdometerKm) && !has(Keys.gpsLat))
          const TripGap(
            'distance',
            'No odometer and no GPS: no distance, so no Wh/mi',
          ),
        if (!has(Keys.batterySocPct))
          const TripGap('soc', 'No state of charge'),
        if (!has(Keys.ctrlMotorTempC) && !has(Keys.ctrlIgbtTempC))
          const TripGap('temps', 'No motor or controller temperature'),
        if (!has(Keys.gpsLat) || !has(Keys.gpsLon))
          const TripGap('route', 'No GPS fix: no route'),
      ];
}
