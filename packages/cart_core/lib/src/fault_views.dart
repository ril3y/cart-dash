import 'dart:math' as math;

import 'package:excar_driver/excar_driver.dart';
import 'package:excar_tables/excar_tables.dart';

/// One fault/alarm definition from the controller's fault table, as plain
/// data for the UI (no driver types leave cart_core).
class FaultInfo {
  const FaultInfo({
    required this.code,
    required this.name,
    this.effect,
    this.remedy,
    this.isFault = false,
    this.isAlarm = false,
  });

  final int code;
  final String name;

  /// What the controller does, e.g. "ShutdownMotor; ShutdownThrottle;".
  final String? effect;

  /// What to check (English text from the vendor table).
  final String? remedy;
  final bool isFault;
  final bool isAlarm;

  static FaultInfo _of(FaultDef d) => FaultInfo(
        code: d.code,
        name: d.fromFallback ? '${d.name} (per fallback table)' : d.name,
        effect: _clean(d.effect),
        remedy: _clean(d.remedy),
        isFault: d.faultIndex != null,
        isAlarm: d.alarmIndex != null,
      );
}

String? _clean(String? s) {
  if (s == null) return null;
  final t =
      s.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).join('\n');
  return t.isEmpty ? null : t;
}

/// Name / effect / remedy lookup for one firmware table (e.g. TFW-P0301).
class FaultCatalog {
  FaultCatalog(this.table, Map<int, FaultInfo> byCode)
      : byCode = Map.unmodifiable(byCode);

  final String table;
  final Map<int, FaultInfo> byCode;

  FaultInfo? operator [](int code) => byCode[code];
}

/// What the motor and the pack were doing when a history record was set
/// (stored by the controller with every record; same fields and scales as
/// the vendor tool's history table).
class FaultSnapshot {
  const FaultSnapshot({
    required this.packVolts,
    required this.packAmps,
    required this.motorRpm,
    required this.motorAmps,
    required this.motorTempC,
    required this.igbtTempC,
    this.speedMph,
  });

  /// Pack (DC bus) voltage at the controller.
  final double packVolts;

  /// Pack current; positive = drawing from the pack.
  final double packAmps;
  final double motorRpm;
  final double motorAmps;
  final int motorTempC;

  /// Controller power-stage temperature.
  final int igbtTempC;

  /// Cart speed from [motorRpm] (gear ratio and tyre size, like the live
  /// `drive.speed_from_rpm_mph`); null when not known.
  final double? speedMph;

  /// Pack resistance implied by sagging from [restVolts] to [packVolts] at
  /// [packAmps], in ohms. Null without a real draw (under 20 A) or a sag.
  double? resistanceOhms(double restVolts) {
    if (packAmps < 20) return null;
    final sag = restVolts - packVolts;
    if (sag <= 0) return null;
    return sag / packAmps;
  }

  Map<String, Object> toJson() => {
        'v': packVolts,
        'a': packAmps,
        'rpm': motorRpm,
        'motorA': motorAmps,
        'motorC': motorTempC,
        'igbtC': igbtTempC,
        if (speedMph != null) 'mph': speedMph!,
      };

  static FaultSnapshot fromJson(Map<String, Object?> j) => FaultSnapshot(
        packVolts: (j['v'] as num).toDouble(),
        packAmps: (j['a'] as num).toDouble(),
        motorRpm: (j['rpm'] as num).toDouble(),
        motorAmps: (j['motorA'] as num).toDouble(),
        motorTempC: (j['motorC'] as num).toInt(),
        igbtTempC: (j['igbtC'] as num).toInt(),
        speedMph: (j['mph'] as num?)?.toDouble(),
      );
}

/// One entry of the controller's fault/alarm history ring: code, ring
/// slot, recorded runtime, controller state and the [snapshot] taken when
/// it was set. The controller stores no odometer or date with a record.
class FaultHistoryEntry {
  const FaultHistoryEntry({
    required this.alarm,
    required this.order,
    required this.slot,
    required this.code,
    required this.runtimeSeconds,
    required this.mcState,
    this.subcode = 0,
    this.snapshot,
    this.info,
  });

  /// True for the alarm history, false for the fault history.
  final bool alarm;

  /// 0 = oldest. Records are ordered by ring slot, not by time.
  final int order;
  final int slot;

  /// Fault-table code (after BCD normalisation).
  final int code;
  final int subcode;

  /// Controller runtime when recorded. Approximate: unsaved seconds are
  /// lost at key-off.
  final int runtimeSeconds;
  final int mcState;

  /// Null only in histories cached before snapshots were read.
  final FaultSnapshot? snapshot;
  final FaultInfo? info;

  String get name => info?.name ?? 'Code $code';

  /// "approx. 12:34:56" (controller runtime h:mm:ss).
  String get approxRuntime => 'approx. ${runtimeHms(runtimeSeconds)}';

  Map<String, Object?> toJson() => {
        'alarm': alarm,
        'order': order,
        'slot': slot,
        'code': code,
        'sub': subcode,
        't': runtimeSeconds,
        'state': mcState,
        if (snapshot != null) 'snap': snapshot!.toJson(),
      };

  static FaultHistoryEntry fromJson(
      Map<String, Object?> j, FaultCatalog? catalog) {
    final code = (j['code'] as num).toInt();
    final snap = j['snap'] as Map?;
    return FaultHistoryEntry(
      alarm: j['alarm'] as bool,
      order: (j['order'] as num).toInt(),
      slot: (j['slot'] as num).toInt(),
      code: code,
      subcode: (j['sub'] as num?)?.toInt() ?? 0,
      runtimeSeconds: (j['t'] as num).toInt(),
      mcState: (j['state'] as num).toInt(),
      snapshot: snap == null
          ? null
          : FaultSnapshot.fromJson(snap.cast<String, Object?>()),
      info: catalog?[code],
    );
  }
}

/// "12:34:56" from seconds.
String runtimeHms(int seconds) {
  final h = seconds ~/ 3600, m = seconds % 3600 ~/ 60, s = seconds % 60;
  return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
}

/// Fault + alarm history, oldest first within each list, with the
/// controller's lifetime counts per code.
class FaultHistoryView {
  const FaultHistoryView({
    required this.faults,
    required this.alarms,
    required this.readAt,
    this.faultCounts = const {},
    this.alarmCounts = const {},
    this.table,
  });

  final List<FaultHistoryEntry> faults;
  final List<FaultHistoryEntry> alarms;

  /// When this was read from the controller (wall clock).
  final DateTime readAt;

  /// Lifetime count per fault / alarm code (the controller's counters; they
  /// keep counting after the 9-record history ring wraps).
  final Map<int, int> faultCounts;
  final Map<int, int> alarmCounts;

  /// Fault table the codes resolve against (e.g. TFW-P0301).
  final String? table;

  int? countFor(FaultHistoryEntry e) =>
      (e.alarm ? alarmCounts : faultCounts)[e.code];

  Map<String, Object?> toJson() => {
        'v': 1,
        'readAt': readAt.toIso8601String(),
        if (table != null) 'table': table,
        'faults': [for (final e in faults) e.toJson()],
        'alarms': [for (final e in alarms) e.toJson()],
        'faultCounts': {
          for (final e in faultCounts.entries) '${e.key}': e.value
        },
        'alarmCounts': {
          for (final e in alarmCounts.entries) '${e.key}': e.value
        },
      };

  /// From [toJson]; names and remedies come from [catalog].
  static FaultHistoryView fromJson(
      Map<String, Object?> j, FaultCatalog? catalog) {
    List<FaultHistoryEntry> list(String k) => [
          for (final e in (j[k] as List? ?? const []))
            FaultHistoryEntry.fromJson(
                (e as Map).cast<String, Object?>(), catalog)
        ];
    Map<int, int> counts(String k) => {
          for (final e in ((j[k] as Map?) ?? const {}).entries)
            int.parse('${e.key}'): (e.value as num).toInt()
        };
    return FaultHistoryView(
      faults: list('faults'),
      alarms: list('alarms'),
      readAt: DateTime.parse(j['readAt'] as String),
      faultCounts: counts('faultCounts'),
      alarmCounts: counts('alarmCounts'),
      table: j['table'] as String?,
    );
  }
}

/// Catalog from a driver fault table (internal to cart_core).
FaultCatalog faultCatalogFromTable(FaultTable t) => FaultCatalog(t.table, {
      for (final d in t.fallback) d.code: FaultInfo._of(d),
      for (final d in t.byCode.values) d.code: FaultInfo._of(d),
    });

/// History view from the driver's decoded blocks (internal to cart_core).
FaultHistoryView faultHistoryFromDriver(
    ExcarFaults f, FaultCatalog catalog, DateTime at,
    [PollerConfig poller = const PollerConfig()]) {
  List<FaultHistoryEntry> list(FaultSet s) {
    final recs = s.history.chronological;
    return [
      for (var i = 0; i < recs.length; i++)
        FaultHistoryEntry(
          alarm: s.alarms,
          order: i,
          slot: recs[i].slot,
          code: normalizeCode(recs[i].rawCode, s.swId),
          subcode: recs[i].subcode,
          runtimeSeconds: recs[i].timeS,
          mcState: recs[i].mcState,
          snapshot: _snapshot(recs[i].analog, poller),
          info: catalog[normalizeCode(recs[i].rawCode, s.swId)],
        ),
    ];
  }

  Map<int, int> counts(FaultSet s) => {
        for (final (_, n, def) in s.nonZeroCounters)
          if (def != null) def.code: n,
      };

  return FaultHistoryView(
    faults: list(f.faults),
    alarms: list(f.alarms),
    readAt: at,
    faultCounts: counts(f.faults),
    alarmCounts: counts(f.alarms),
    table: catalog.table,
  );
}

/// Same derivation as the poller's `speedFromRpmKmh`.
double _mphFromRpm(double rpm, PollerConfig c) =>
    (rpm / c.gearRatio * math.pi * c.tyreDiameterM * 60 / 1000).abs() /
    1.609344;

FaultSnapshot _snapshot(HistorySnapshot a,
        [PollerConfig c = const PollerConfig()]) =>
    FaultSnapshot(
      packVolts: a.dcVoltageV,
      packAmps: a.dcCurrentA,
      motorRpm: a.motorRpm,
      motorAmps: a.motorCurrentA,
      motorTempC: a.motorTempC,
      igbtTempC: a.igbtTempC,
      speedMph: _mphFromRpm(a.motorRpm, c),
    );
