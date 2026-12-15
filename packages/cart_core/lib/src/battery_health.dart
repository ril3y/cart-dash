import 'package:charger_health/charger_health.dart';
import 'package:lester_protocol/lester_protocol.dart';

import 'battery_estimate.dart';

/// A logged watering (the Battery screen's "Log watering" row).
class WateringLog {
  const WateringLog(this.at, {this.chargeCount});
  final DateTime at;

  /// The charger's total charge count when it was logged, if known.
  final int? chargeCount;
}

/// One finding from `charger_health`, as plain data.
class HealthFindingView {
  const HealthFindingView({
    required this.id,
    required this.severity,
    required this.title,
    required this.detail,
    required this.recommendation,
  });

  final String id;

  /// `info | advice | warning | critical`.
  final String severity;
  final String title;
  final String detail;
  final String recommendation;
}

/// One charge for the cycle sparkline.
class CycleSample {
  const CycleSample(
      {required this.chargeId,
      required this.ampHours,
      required this.minutes,
      required this.postCharge});
  final int chargeId;
  final double ampHours;
  final int minutes;

  /// The charge ran the equalize / balance stage.
  final bool postCharge;
}

/// What the Battery screen shows. Plain data: no charger types leave
/// cart_core.
class BatteryHealthView {
  const BatteryHealthView({
    required this.grade,
    required this.gradeLabel,
    required this.findings,
    required this.needs,
    required this.wateringLine,
    required this.wateringOverdue,
    required this.equalizeLine,
    required this.cycles,
    required this.totalCharges,
    required this.source,
    required this.at,
    this.observedLifetimeCharges,
  });

  /// A..D, or null when there is not enough history to judge.
  ///
  /// `charger_health` has no grade of its own; this maps its worst finding:
  /// none/info = A, advice = B, warning = C, critical = D.
  final String? grade;
  final String gradeLabel;
  final List<HealthFindingView> findings;

  /// Data still missing for a full checkup.
  final List<String> needs;
  final String wateringLine;
  final bool wateringOverdue;
  final String equalizeLine;

  /// Oldest first.
  final List<CycleSample> cycles;
  final int totalCharges;

  /// The lifetime charge count as a real device reported it (a live
  /// charger's cycle counter); null when no device said, as for demo
  /// history. Only this may be saved as the cart's count; [totalCharges]
  /// can be worked out from whatever history was read.
  final int? observedLifetimeCharges;

  /// Where the history came from, e.g. `charger.sim (demo history)`.
  final String source;
  final DateTime at;

  static String? gradeFor(Severity? worst, {required bool enoughData}) {
    if (worst == null || worst == Severity.info) {
      return enoughData ? 'A' : null;
    }
    return switch (worst) {
      Severity.info => 'A',
      Severity.advice => 'B',
      Severity.warning => 'C',
      Severity.critical => 'D',
    };
  }

  static String labelFor(String? grade) => switch (grade) {
        'A' => 'Healthy',
        'B' => 'Worth a look',
        'C' => 'Needs attention',
        'D' => 'Act soon',
        _ => 'Not enough history yet',
      };
}

/// Builds the view from charger history with `charger_health`. Pure.
BatteryHealthView evaluateBatteryHealth({
  required List<HistoryRecord> history,
  required DateTime now,
  required String source,
  int? totalCharges,
  List<WateringLog> watering = const [],
  PackModel pack = const PackModel(),
  WateringPolicy policy = const WateringPolicy(),
}) {
  final total = totalCharges ??
      history.fold<int>(0, (m, r) => r.chargeId > m ? r.chargeId : m);
  final chemistry = switch (pack.chemistry) {
    PackChemistry.flooded => Chemistry.flooded,
    PackChemistry.agm => Chemistry.agm,
    PackChemistry.gel => Chemistry.gel,
    PackChemistry.lithium => Chemistry.lithium,
    // No checkup, watering or equalize advice without the chemistry: every
    // rule behind them depends on it.
    PackChemistry.unknown => null,
  };
  if (chemistry == null) {
    return BatteryHealthView(
      grade: null,
      gradeLabel: 'Pack chemistry not set',
      findings: const [],
      needs: const ['The pack chemistry (Settings › Cart setup)'],
      wateringLine: 'Unknown chemistry: no watering advice',
      wateringOverdue: false,
      equalizeLine: 'Unknown chemistry: no equalize advice',
      cycles: const [],
      totalCharges: total,
      source: source,
      at: now,
    );
  }
  final events = [
    for (final w in watering)
      MaintenanceEvent(
          serial: 'cart',
          kind: MaintenanceKind.watered,
          at: w.at,
          chargeCount: w.chargeCount),
  ];
  final report = const HealthEngine().evaluate(HealthInputs(
    now: now,
    pack: BatteryPack(
        serial: 'cart',
        chemistry: chemistry,
        nominalVolts: pack.nominalV.round()),
    history: history,
    maintenance: events,
    policy: policy,
    totalChargeCycles: total,
  ));
  final enough = !report.needs.any((n) => n.startsWith('Needs '));
  final grade = BatteryHealthView.gradeFor(report.worst, enoughData: enough);

  String waterLine;
  var overdue = false;
  if (chemistry.isSealed) {
    waterLine = 'Sealed pack: no watering';
  } else {
    final due = wateringDue(
        policy: policy, events: events, now: now, totalChargeCycles: total);
    overdue = due.overdue;
    waterLine = due.describe(now);
  }

  String eqLine;
  if (chemistry.isSealed) {
    eqLine = 'Sealed pack: never equalize';
  } else {
    final eq = equalizeStats(history);
    if (eq == null) {
      eqLine = 'No equalize in the charge history';
    } else {
      final since = eq.chargesSince;
      final last = since == 0
          ? 'Last equalize: the latest charge'
          : 'Last equalize: $since charge${since == 1 ? '' : 's'} ago';
      final every = eq.medianInterval;
      eqLine = every == null ? last : '$last · usually every $every';
    }
  }

  final asc = history.toList()
    ..sort((a, b) => a.chargeId.compareTo(b.chargeId));
  return BatteryHealthView(
    grade: grade,
    gradeLabel: BatteryHealthView.labelFor(grade),
    findings: [
      for (final f in report.findings)
        HealthFindingView(
            id: f.id,
            severity: f.severity.name,
            title: f.title,
            detail: f.detail,
            recommendation: f.recommendation),
    ],
    needs:
        report.needs.where((n) => n != 'Reading the charge profile').toList(),
    wateringLine: waterLine,
    wateringOverdue: overdue,
    equalizeLine: eqLine,
    cycles: [
      for (final r in asc)
        CycleSample(
            chargeId: r.chargeId,
            ampHours: r.ampHours,
            minutes: r.chargeTimeMinutes,
            postCharge: ranPostCharge(r)),
    ],
    totalCharges: total,
    source: source,
    at: now,
  );
}

/// Demo charge history for sim mode: a separate in-memory
/// [SimulatedCharger] (never the session's transport, never hardware),
/// read through the normal history request (fn `history`, read-only).
Future<(List<HistoryRecord>, int)> simulatedChargeHistory(
    {int count = 30}) async {
  final sim = SimulatedCharger(
      deviceId: 'SIM-HISTORY',
      responseDelay: Duration.zero,
      heartbeatInterval: const Duration(hours: 1),
      historyCount: count,
      degradingHistory: true);
  try {
    await sim.connect();
    final client = ChargerClient(sim);
    final recs = await client.history().toList();
    return (recs, sim.totalChargeCycles);
  } finally {
    await sim.dispose();
  }
}
