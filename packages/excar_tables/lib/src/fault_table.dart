import 'dart:convert';

/// One row of a firmware's fault table (English fields only).
///
/// A fault/alarm is *active* when bit [faultIndex] (faults) or [alarmIndex]
/// (alarms) of the 64-bit status mask is set.
class FaultDef {
  const FaultDef({
    required this.code,
    required this.name,
    this.faultIndex,
    this.alarmIndex,
    this.effect,
    this.remedy,
    this.setClear,
    this.fromFallback = false,
  });

  final int code;
  final String name;
  final int? faultIndex;
  final int? alarmIndex;
  final String? effect;
  final String? remedy;
  final String? setClear;

  /// Row taken from the ICONLive copy of the same table, because the
  /// ExCarLIVE table leaves that bit undefined (Python `decode_active`
  /// fallback, labelled "(per fallback table)").
  final bool fromFallback;

  factory FaultDef.fromJson(Map<String, dynamic> j, {bool fallback = false}) =>
      FaultDef(
        code: j['code'] as int,
        name: j['name'] as String,
        faultIndex: j['fi'] as int?,
        alarmIndex: j['ai'] as int?,
        effect: j['effect'] as String?,
        remedy: j['remedy'] as String?,
        setClear: j['setClear'] as String?,
        fromFallback: fallback,
      );

  Map<String, Object> toJson() => {
        'code': code,
        'name': name,
        if (faultIndex != null) 'fi': faultIndex!,
        if (alarmIndex != null) 'ai': alarmIndex!,
        if (effect != null) 'effect': effect!,
        if (remedy != null) 'remedy': remedy!,
        if (setClear != null) 'setClear': setClear!,
      };

  @override
  String toString() => 'FaultDef($code $name)';
}

/// Fault/alarm definitions for one firmware table.
class FaultTable {
  FaultTable(this.table, List<FaultDef> rows, List<FaultDef> fallback,
      {this.source, this.sourceSha256})
      : byCode = {for (final r in rows) r.code: r},
        fallback = List.unmodifiable(fallback);

  final String table;
  final Map<int, FaultDef> byCode;
  final List<FaultDef> fallback;
  final String? source;
  final String? sourceSha256;

  factory FaultTable.fromJson(Map<String, dynamic> j) => FaultTable(
        j['table'] as String,
        [
          for (final r in j['rows'] as List)
            FaultDef.fromJson(r as Map<String, dynamic>)
        ],
        [
          for (final r in (j['fallback'] as List?) ?? const [])
            FaultDef.fromJson(r as Map<String, dynamic>, fallback: true)
        ],
        source: j['source'] as String?,
        sourceSha256: j['sha256'] as String?,
      );

  factory FaultTable.parse(String json) =>
      FaultTable.fromJson(jsonDecode(json) as Map<String, dynamic>);

  /// Definition for status-mask bit [bit]; primary rows win, then fallback.
  FaultDef? forBit(int bit, {required bool alarms}) {
    int? idx(FaultDef f) => alarms ? f.alarmIndex : f.faultIndex;
    for (final f in byCode.values) {
      if (idx(f) == bit) return f;
    }
    for (final f in fallback) {
      if (idx(f) == bit) return f;
    }
    return null;
  }
}
