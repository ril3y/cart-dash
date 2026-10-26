import 'package:excar_tables/excar_tables.dart';

import 'excar_source.dart';

/// One controller variable as the Controller app shows it (plain data; no
/// driver types leave cart_core).
class ControllerValue {
  const ControllerValue({
    required this.name,
    required this.label,
    required this.group,
    required this.text,
    this.value,
    this.unit,
    this.help,
    this.retained = false,
    this.raw,
  });

  /// Firmware symbol, e.g. `BatEmptyVolts`.
  final String name;

  /// Vendor label, e.g. "BDI Empty Volts" (the symbol when there is none).
  final String label;

  /// Vendor menu group, e.g. "Battery".
  final String group;

  /// Display text: the scaled number with its decimals, or the enum label.
  final String text;

  /// Scaled number; null for an enum label.
  final num? value;
  final String? unit;
  final String? help;

  /// A setting stored in the controller (vs a live reading).
  final bool retained;

  /// The raw register value.
  final int? raw;

  Map<String, Object?> toJson() => {
        'n': name,
        'l': label,
        'g': group,
        't': text,
        if (value != null) 'v': value,
        if (unit != null) 'u': unit,
        if (help != null) 'h': help,
        if (retained) 'r': 1,
        if (raw != null) 'raw': raw,
      };

  static ControllerValue fromJson(Map<String, Object?> j) => ControllerValue(
        name: j['n'] as String,
        label: j['l'] as String,
        group: j['g'] as String,
        text: j['t'] as String,
        value: j['v'] as num?,
        unit: j['u'] as String?,
        help: j['h'] as String?,
        retained: j['r'] == 1,
        raw: (j['raw'] as num?)?.toInt(),
      );
}

/// A set of values read together.
class ControllerReadout {
  const ControllerReadout({
    required this.readAt,
    required this.values,
    this.table,
  });

  final DateTime readAt;
  final List<ControllerValue> values;
  final String? table;

  /// Groups in table order, each with its values.
  Map<String, List<ControllerValue>> get byGroup {
    final out = <String, List<ControllerValue>>{};
    for (final v in values) {
      (out[v.group] ??= []).add(v);
    }
    return out;
  }

  ControllerValue? operator [](String name) {
    for (final v in values) {
      if (v.name == name) return v;
    }
    return null;
  }

  Map<String, Object?> toJson() => {
        'v': 1,
        'readAt': readAt.toIso8601String(),
        if (table != null) 'table': table,
        'values': [for (final v in values) v.toJson()],
      };

  static ControllerReadout fromJson(Map<String, Object?> j) =>
      ControllerReadout(
        readAt: DateTime.parse(j['readAt'] as String),
        table: j['table'] as String?,
        values: [
          for (final v in (j['values'] as List? ?? const []))
            ControllerValue.fromJson((v as Map).cast<String, Object?>())
        ],
      );
}

/// Which variables a readout covers.
enum ReadoutKind {
  /// Settings stored in the controller (vendor "Retain" Y).
  settings,

  /// Everything else the vendor UI shows: live readings and states.
  live,
}

/// Vendor groups that are not for people: unused slots, internals, debug.
const kHiddenGroups = {'RESERVED', 'INTERNAL', 'FFFF', 'Debug Parameter'};

/// Variables of [kind] in [table], the way the vendor UI would list them
/// (display conditions are applied after the read, see [readReadout]).
List<VarDef> readoutVars(VarTable table, ReadoutKind kind) => [
      for (final v in table.vars.values)
        if (v.group != null &&
            !kHiddenGroups.contains(v.group) &&
            v.special != 'POINTER' &&
            v.special != 'SCALE' &&
            v.showIf?.trim().toLowerCase() != '(false)' &&
            v.retained == (kind == ReadoutKind.settings))
          v
    ];

/// Reads [kind] from the controller (READMEM only, bulk lane; settings are
/// read twice) and keeps what the vendor UI would show for this
/// controller's configuration. With [groups], only the variables of those
/// vendor groups (a faster partial read; display conditions still apply).
Future<ControllerReadout> readReadout(
    ExcarBusSource src, ReadoutKind kind, DateTime at,
    {Set<String>? groups}) async {
  final table = src.varTable;
  if (table == null) throw StateError('controller not connected');
  final vars = [
    for (final v in readoutVars(table, kind))
      if (groups == null || groups.contains(v.group)) v
  ];
  final conds = <String, ShowCondition>{};
  final needed = <String>{};
  for (final v in vars) {
    final c = v.showIf;
    if (c == null) continue;
    try {
      final sc = conds[v.name] = ShowCondition.parse(c);
      needed.addAll(sc.variables);
    } on FormatException {
      // Unparsable: shown.
    }
  }
  final extra = [
    for (final n in needed)
      if (table.vars[n] != null && !vars.any((v) => v.name == n)) table.vars[n]!
  ];
  final raw = await src
      .readVars([...vars, ...extra], verified: kind == ReadoutKind.settings);
  final scales = src.scales;
  final out = <ControllerValue>[];
  for (final v in vars) {
    final r = raw[v.name];
    if (r == null) continue;
    if (conds[v.name]?.eval(raw) == false) continue;
    if (isUnwritten(v, r)) continue;
    out.add(controllerValue(v, r, scales));
  }
  return ControllerReadout(readAt: at, values: out, table: table.name);
}

/// The firmware fills RAM it never writes with 0xA5 (the vendor table's
/// initial value for unused slots is 42405 = 0xA5A5). A variable holding
/// exactly that pattern is not used by this firmware: on 2026-10-18 five
/// Speed Control values and one each in BMS Monitor, Restraint and Paddle
/// read 0xA5A5 (shown as -23131 / -46262.118).
bool isUnwritten(VarDef v, int raw) {
  final mask = v.size >= 4 ? 0xFFFFFFFF : (v.size == 2 ? 0xFFFF : 0xFF);
  final fill = v.size >= 4 ? 0xA5A5A5A5 : (v.size == 2 ? 0xA5A5 : 0xA5);
  return (raw & mask) == fill;
}

/// Variables the vendor table leaves unscaled although they are volts:
/// each matched DCVoltage at the same moment on 2026-10-18 (BatSocLevel
/// 4862, DCVoltageGen 4866, DCVoltageMot 4864 with DCVoltage 4865 = 48.65 V)
/// or is plainly millivolts (BatCellVolts 2000 = 2.000 V per lead-acid
/// cell).
const Map<String, (String scale, String unit, int decimals)> kScaleFixes = {
  'BatSocLevel': ('1/U16VoltageScale', 'V', 2),
  'DCVoltageGen': ('1/U16VoltageScale', 'V', 2),
  'DCVoltageMot': ('1/U16VoltageScale', 'V', 2),
  'BatCellVolts': ('1/1000', 'V', 3),
  // Its siblings (LowSocDegradeCoeff, BatPwrOutDegradeCoeff, ...) read
  // 10000 = 100.0 % with scale 1/100; this one has no scale in the table.
  'FinalDegradeCoeff': ('1/100', '%', 1),
};

/// A digital input (`FwdDI`, `BrakeDI`, ...): 0 / 1 read as Off / On.
bool _isDigitalInput(VarDef v) =>
    v.name.endsWith('DI') && v.labels == null && v.unit == null;

/// The vendor's unit spellings, as the rest of the dash writes them.
String? tidyUnit(String? u) => switch (u?.trim()) {
      null || '' || 'null' => null,
      'KW' || 'Kw' => 'kW',
      'KM/H' || 'Km/h' => 'km/h',
      'RPM' || 'Rpm' => 'rpm',
      '℃' => '°C',
      final x => x,
    };

/// [v] with raw value [raw], formatted.
ControllerValue controllerValue(VarDef v, int raw, Map<String, num> scales) {
  final fix = kScaleFixes[v.name];
  if (fix != null) {
    v = VarDef(
        name: v.name,
        addr: v.addr,
        type: v.type,
        size: v.size,
        scaleFormula: fix.$1,
        unit: fix.$2,
        decimals: fix.$3,
        displayName: v.displayName,
        group: v.group,
        help: v.help,
        retained: v.retained);
  }
  final label =
      (v.displayName ?? v.name).replaceAll(RegExp(r'\s+'), ' ').trim();
  final labels =
      v.labels ?? (_isDigitalInput(v) ? const {0: 'Off', 1: 'On'} : null);
  if (labels != null) {
    return ControllerValue(
        name: v.name,
        label: label,
        group: v.group ?? '',
        text: labels[raw] ?? '$raw',
        help: v.help,
        retained: v.retained,
        raw: raw);
  }
  num? value;
  try {
    value = v.scaled(raw, scales);
  } on Object {
    value = null;
  }
  final d = v.decimals ?? 0;
  final text = value == null
      ? '$raw'
      : (value is int ? '$value' : value.toStringAsFixed(d));
  return ControllerValue(
      name: v.name,
      label: label,
      group: v.group ?? '',
      text: text,
      value: value,
      unit: tidyUnit(v.unit),
      help: v.help,
      retained: v.retained,
      raw: raw);
}

/// Which controller this is (FIXADR identity registers) and its table.
class ControllerInfoView {
  const ControllerInfoView({
    required this.table,
    required this.frameId,
    required this.configId,
    required this.swId,
    required this.swVer,
    required this.motId,
    required this.motType,
    required this.fwId,
    required this.fwVer,
  });

  final String table;
  final int frameId;
  final int configId;
  final int swId;
  final int swVer;
  final int motId;
  final int motType;
  final int fwId;
  final int fwVer;
}

/// One shipped input map, for the owner's manual pick.
class InputMapOption {
  const InputMapOption(
      {required this.id,
      required this.name,
      required this.verified,
      required this.matches});
  final String id;
  final String name;

  /// Every sensed input in it was checked on a real cart.
  final bool verified;

  /// Its `match` fits the connected controller's identity.
  final bool matches;
}

/// One semantic input of the active map.
class InputMapInputView {
  const InputMapInputView(
      {required this.id,
      required this.label,
      this.source,
      this.verified,
      this.note});

  /// `park_brake`, `brake_pedal`, ...
  final String id;

  /// "Parking brake".
  final String label;

  /// `DISignal bit 14 active-low`; null = not sensed on this cart.
  final String? source;

  /// Date checked on a real cart, or null (vendor logic / not sensed).
  final String? verified;
  final String? note;
}

/// The controller input map in use (Controller › Info).
class InputMapView {
  const InputMapView({
    required this.id,
    required this.name,
    required this.verified,
    required this.manual,
    required this.match,
    required this.inputs,
    required this.options,
    this.source,
    this.overrideProblem,
  });

  /// Null when no map fits the connected controller.
  final String? id;
  final String? name;
  final bool verified;

  /// Picked by the owner (true) or by the controller's identity.
  final bool manual;

  /// The identity the map applies to, e.g. `table TFW-P0301 · firmware 3.1`.
  final String? match;
  final String? source;
  final List<InputMapInputView> inputs;
  final List<InputMapOption> options;

  /// Why the owner's pick is not in use.
  final String? overrideProblem;
}

/// [InputMapView] for [src] (null before it has identified the controller).
InputMapView? inputMapView(ExcarBusSource src) {
  final sel = src.inputMap;
  if (sel == null) return null;
  final m = sel.map;
  final info = src.info!;
  final id = ControllerIdentityFacts(
      table: info.table,
      fwId: info.identity.fwId,
      fwVer: info.identity.fwVer,
      configId: info.identity.configId,
      swId: info.identity.swId,
      swVer: info.identity.swVer,
      motId: info.identity.motId);
  return InputMapView(
    id: m?.id,
    name: m?.name,
    verified: m?.verified ?? false,
    manual: sel.choice == InputMapChoice.manual,
    match: m?.match.describe(),
    source: m?.source,
    overrideProblem: sel.overrideProblem,
    inputs: [
      if (m != null)
        for (final k in kInputIds)
          if (m.inputs.containsKey(k))
            InputMapInputView(
                id: k,
                label: kInputLabels[k]!,
                source: m.inputs[k]?.describe(),
                verified: m.inputs[k]?.verified,
                note: m.inputs[k]?.note),
    ],
    options: [
      for (final o in src.inputMaps)
        InputMapOption(
            id: o.id,
            name: o.name,
            verified: o.verified,
            matches:
                o.match.matches(id) && o.problemsOn(src.varTable!).isEmpty),
    ],
  );
}
