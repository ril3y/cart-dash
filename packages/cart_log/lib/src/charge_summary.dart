import 'package:vehicle_bus/vehicle_bus.dart';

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

  /// The charger's own amp-hour counter at the end (what it put in).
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

/// The best "Ah in" for a charge: the charger's counter, else the curve.
double? chargeAhIn(Map<String, double> m) =>
    m[ChargeMetrics.ahCharger] ?? m[ChargeMetrics.ahIntegrated];

/// Sums up a charge: duration, Ah and Wh in, peak amps, end volts, AC line,
/// battery temperature, SOC start/end, and time per stage.
class ChargeAnalyzer implements SessionAnalyzer {
  const ChargeAnalyzer({this.maxGap = const Duration(minutes: 2)});

  /// A longer silence between two samples is a gap (no data), not a flat
  /// line: it is left out of the integrals.
  final Duration maxGap;

  @override
  String get type => SessionTypes.charge;

  @override
  int get version => 1;

  @override
  List<String> get inputs => const [
        Keys.chargerVolts,
        Keys.chargerAmps,
        Keys.chargerAmpHours,
        Keys.chargerAcVolts,
        Keys.chargerBatteryTempC,
        Keys.chargerSocPct,
        Keys.chargerStage,
      ];

  @override
  Map<String, double> summarize(
      SessionRecord session, Map<String, List<SamplePoint>> samples) {
    final end = session.endedAt ?? session.lastSeenAt;
    List<SamplePoint> nums(String k) => [
          for (final p in samples[k] ?? const <SamplePoint>[])
            if (p.value != null) p
        ];
    final volts = nums(Keys.chargerVolts);
    final amps = nums(Keys.chargerAmps);
    final ah = nums(Keys.chargerAmpHours);
    final ac = nums(Keys.chargerAcVolts);
    final temp = nums(Keys.chargerBatteryTempC);
    final soc = nums(Keys.chargerSocPct);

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
      final i = integrate(amps, null);
      m[ChargeMetrics.ahIntegrated] = i.area / 3600;
      m[ChargeMetrics.coveredS] = i.covered;
    }
    if (amps.isNotEmpty && volts.isNotEmpty) {
      m[ChargeMetrics.whIn] = integrate(amps, volts).area / 3600;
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
    if (soc.isNotEmpty) m[ChargeMetrics.socEnd] = soc.last.value!;
    for (final e
        in stageTimes(samples[Keys.chargerStage] ?? const [], end).entries) {
      m[ChargeMetrics.stageS(e.key)] = e.value;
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
