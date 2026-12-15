import 'package:vehicle_bus/vehicle_bus.dart';

import 'extras.dart';
import 'legacy.dart';
import 'model.dart';

/// Turns a closed session and its samples into metrics. Pure; versioned so
/// stored metrics can be recomputed when the math changes.
abstract interface class SessionAnalyzer {
  String get type;
  int get version;

  /// The keys [summarize] reads.
  List<String> get inputs;

  Map<String, double> summarize(
      SessionRecord session, Map<String, List<SamplePoint>> samples);
}

/// Metric names of a charge summary.
abstract final class ChargeMetrics {
  static const durationS = 'duration_s';

  /// The charge counter at the end (`battery.charge_ah`: a device's own
  /// counter, else the pack model's count of the charge current). The
  /// name is from v1, when only the charger had one.
  static const ahCharger = 'ah_charger';

  /// ∫A dt from the recorded curve (gaps over [ChargeAnalyzer.maxGap] not
  /// bridged).
  static const ahIntegrated = 'ah_integrated';

  /// ∫V·A dt from the recorded curve.
  static const whIn = 'wh_in';
  static const peakA = 'peak_a';
  static const endV = 'end_v';
  static const acVAvg = 'ac_v_avg';
  static const acVMin = 'ac_v_min';
  static const tempCMax = 'temp_c_max';
  static const tempCEnd = 'temp_c_end';
  static const socStart = 'soc_start';
  static const socEnd = 'soc_end';

  /// Seconds spent in a stage: `stage_s.bulk`, `stage_s.absorb`, ...
  static String stageS(String stage) => 'stage_s.$stage';
  static const stagePrefix = 'stage_s.';

  /// Seconds of the session covered by curve samples.
  static const coveredS = 'covered_s';
}

/// The best "Ah in" for a charge: the counter, else the curve.
double? chargeAhIn(Map<String, double> m) =>
    m[ChargeMetrics.ahCharger] ?? m[ChargeMetrics.ahIntegrated];

/// Sums up a charge from the pack model (`battery.*`): duration, Ah and Wh
/// in, peak amps, end volts, pack temperature, SOC start/end (the dash's
/// own), time per stage when a device reports stages, and the charger's
/// AC line when one does ([ChargerExtras]).
///
/// v2: on `battery.*`; SOC end is the dash's `battery.soc_pct` (v1: the
/// charger's own estimate).
class ChargeAnalyzer implements SessionAnalyzer {
  const ChargeAnalyzer(
      {this.maxGap = const Duration(minutes: 2),
      this.legacy = const LegacyPackMap()});

  /// Reads sessions recorded before `battery.*` (v1).
  final LegacyPackMap legacy;

  /// A longer silence between two samples is a gap (no data), not a flat
  /// line: it is left out of the integrals.
  final Duration maxGap;

  @override
  String get type => SessionTypes.charge;

  @override
  int get version => 2;

  @override
  List<String> get inputs => LegacyPackMap.withSources(type, const [
        Keys.batteryVoltage,
        Keys.batteryCurrent,
        Keys.batteryChargeAh,
        Keys.batteryTempC,
        Keys.batterySocPct,
        Keys.batteryStage,
        ChargerExtras.acVolts,
      ]);

  @override
  Map<String, double> summarize(
      SessionRecord session, Map<String, List<SamplePoint>> recorded) {
    final samples = legacy.resolve(type, recorded);
    final end = session.endedAt ?? session.lastSeenAt;
    List<SamplePoint> nums(String k) => [
          for (final p in samples[k] ?? const <SamplePoint>[])
            if (p.value != null && !p.at.isAfter(end)) p
        ];
    final volts = nums(Keys.batteryVoltage);
    final amps = nums(Keys.batteryCurrent);
    final ah = nums(Keys.batteryChargeAh);
    final ac = nums(ChargerExtras.acVolts);
    final temp = nums(Keys.batteryTempC);
    final soc = nums(Keys.batterySocPct);
    // Each part of the session (a run, a clock era) on its own: nothing is
    // held from one into the next.
    final ends = partEnds(samples, end);
    ({double area, double covered}) across(
        List<SamplePoint> a, List<SamplePoint>? b) {
      var area = 0.0, covered = 0.0;
      for (final p in byPart({'a': a, if (b != null) 'b': b}).values) {
        final i = integrate(p['a']!, b == null ? null : (p['b'] ?? const []));
        area += i.area;
        covered += i.covered;
      }
      return (area: area, covered: covered);
    }

    final m = <String, double>{
      ChargeMetrics.durationS:
          end.difference(session.startedAt).inMilliseconds / 1000,
    };
    if (ah.isNotEmpty) {
      // The counter may reset as the charge ends: take the highest value.
      m[ChargeMetrics.ahCharger] =
          ah.map((p) => p.value!).reduce((a, b) => a > b ? a : b);
    }
    if (amps.isNotEmpty) {
      m[ChargeMetrics.peakA] =
          amps.map((p) => p.value!).reduce((a, b) => a > b ? a : b);
      final i = across(amps, null);
      m[ChargeMetrics.ahIntegrated] = i.area / 3600;
      m[ChargeMetrics.coveredS] = i.covered;
    }
    if (amps.isNotEmpty && volts.isNotEmpty) {
      m[ChargeMetrics.whIn] = across(amps, volts).area / 3600;
    }
    if (volts.isNotEmpty) {
      // The voltage while current last flowed, not the resting voltage
      // once the charger stopped.
      final lastOn =
          amps.lastWhere((p) => p.value! > 0.5, orElse: () => volts.last);
      final v = volts.lastWhere((p) => !p.at.isAfter(lastOn.at),
          orElse: () => volts.last);
      m[ChargeMetrics.endV] = v.value!;
    }
    if (ac.isNotEmpty) {
      m[ChargeMetrics.acVAvg] =
          ac.map((p) => p.value!).reduce((a, b) => a + b) / ac.length;
      m[ChargeMetrics.acVMin] =
          ac.map((p) => p.value!).reduce((a, b) => a < b ? a : b);
    }
    if (temp.isNotEmpty) {
      m[ChargeMetrics.tempCMax] =
          temp.map((p) => p.value!).reduce((a, b) => a > b ? a : b);
      m[ChargeMetrics.tempCEnd] = temp.last.value!;
    }
    final s0 = session.startSoc;
    if (s0 != null) m[ChargeMetrics.socStart] = s0;
    // The SOC its device's outcome left (kept with the outcome); else the
    // last SOC in the charge.
    final endSoc = session.endSoc;
    if (endSoc != null) {
      m[ChargeMetrics.socEnd] = endSoc;
    } else if (soc.isNotEmpty) {
      m[ChargeMetrics.socEnd] = soc.last.value!;
    }
    final stages = [
      for (final p in samples[Keys.batteryStage] ?? const <SamplePoint>[])
        if (!p.at.isAfter(end)) p
    ];
    for (final e in byPart({'s': stages}).entries) {
      for (final t in stageTimes(e.value['s']!, ends[e.key] ?? end).entries) {
        final name = ChargeMetrics.stageS(t.key);
        m[name] = (m[name] ?? 0) + t.value;
      }
    }
    return m;
  }

  /// Trapezoid ∫ of [a] (times [b] when given, each held at its latest
  /// value) over time, in unit·seconds. Intervals longer than [maxGap] are
  /// skipped. Returns the area and the seconds covered.
  ({double area, double covered}) integrate(
      List<SamplePoint> a, List<SamplePoint>? b) {
    // Merge the two series on a common time line (sample-and-hold of b).
    final times = <DateTime>{
      for (final p in a) p.at,
      if (b != null)
        for (final p in b) p.at
    }.toList()
      ..sort();
    var ia = 0, ib = 0;
    double? va, vb;
    double? prev;
    DateTime? prevT;
    var area = 0.0, covered = 0.0;
    final gap = maxGap.inMilliseconds / 1000;
    for (final t in times) {
      while (ia < a.length && !a[ia].at.isAfter(t)) {
        va = a[ia++].value;
      }
      if (b != null) {
        while (ib < b.length && !b[ib].at.isAfter(t)) {
          vb = b[ib++].value;
        }
      }
      final y =
          va == null ? null : (b == null ? va : (vb == null ? null : va * vb));
      if (y != null && prev != null && prevT != null) {
        final dt = t.difference(prevT).inMilliseconds / 1000;
        if (dt > 0 && dt <= gap) {
          area += (y + prev) / 2 * dt;
          covered += dt;
        }
      }
      if (y != null) {
        prev = y;
        prevT = t;
      }
    }
    return (area: area, covered: covered);
  }

  /// Seconds per stage from the recorded stage samples (each held until the
  /// next one; the last until [end]). Idle is not counted.
  Map<String, double> stageTimes(List<SamplePoint> stage, DateTime end) {
    final out = <String, double>{};
    for (var i = 0; i < stage.length; i++) {
      final s = stage[i].text;
      if (s == null || s == 'idle') continue;
      final to = i + 1 < stage.length ? stage[i + 1].at : end;
      final dt = to.difference(stage[i].at).inMilliseconds / 1000;
      if (dt > 0) out[s] = (out[s] ?? 0) + dt;
    }
    return out;
  }
}
