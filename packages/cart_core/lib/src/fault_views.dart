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

/// One entry of the controller's fault/alarm history ring.
///
/// Only the fields that match independent evidence are carried: code, ring
/// slot, recorded runtime and controller state. The analog snapshot stored
/// with each record (rpm, currents, voltage, temperatures) is unverified on
/// this controller (e.g. 0.87 V @ 157.5 A while parked) and is deliberately
/// NOT exposed here, so the UI cannot show it.
class FaultHistoryEntry {
  const FaultHistoryEntry({
    required this.alarm,
    required this.order,
    required this.slot,
    required this.code,
    required this.runtimeSeconds,
    required this.mcState,
    this.info,
  });

  /// True for the alarm history, false for the fault history.
  final bool alarm;

  /// 0 = oldest. Records are ordered by ring slot, not by time.
  final int order;
  final int slot;

  /// Fault-table code (after BCD normalisation).
  final int code;

  /// Controller runtime when recorded. Approximate: unsaved seconds are
  /// lost at key-off.
  final int runtimeSeconds;
  final int mcState;
  final FaultInfo? info;

  String get name => info?.name ?? 'Code $code';

  /// "approx. 12:34:56" (controller runtime h:mm:ss).
  String get approxRuntime {
    final h = runtimeSeconds ~/ 3600,
        m = runtimeSeconds % 3600 ~/ 60,
        s = runtimeSeconds % 60;
    return 'approx. $h:${m.toString().padLeft(2, '0')}:'
        '${s.toString().padLeft(2, '0')}';
  }
}

/// Fault + alarm history, oldest first within each list.
class FaultHistoryView {
  const FaultHistoryView(
      {required this.faults, required this.alarms, required this.readAt});

  final List<FaultHistoryEntry> faults;
  final List<FaultHistoryEntry> alarms;
  final DateTime readAt;

  /// The history currents/voltages/rpm exist in the controller but are
  /// never exposed (see [FaultHistoryEntry]).
  static const analogFieldsHidden = true;
}

/// Catalog from a driver fault table (internal to cart_core).
FaultCatalog faultCatalogFromTable(FaultTable t) => FaultCatalog(t.table, {
      for (final d in t.fallback) d.code: FaultInfo._of(d),
      for (final d in t.byCode.values) d.code: FaultInfo._of(d),
    });

/// History view from the driver's decoded blocks (internal to cart_core).
FaultHistoryView faultHistoryFromDriver(
    ExcarFaults f, FaultCatalog catalog, DateTime at) {
  List<FaultHistoryEntry> list(FaultSet s) {
    final recs = s.history.chronological;
    return [
      for (var i = 0; i < recs.length; i++)
        FaultHistoryEntry(
          alarm: s.alarms,
          order: i,
          slot: recs[i].slot,
          code: normalizeCode(recs[i].rawCode, s.swId),
          runtimeSeconds: recs[i].timeS,
          mcState: recs[i].mcState,
          info: catalog[normalizeCode(recs[i].rawCode, s.swId)],
        ),
    ];
  }

  return FaultHistoryView(
      faults: list(f.faults), alarms: list(f.alarms), readAt: at);
}
