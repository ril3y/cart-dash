import 'dart:convert';

import 'var_table.dart';

/// Vendor-default input map files shipped in `assets/input_maps/` (see
/// docs/controller/input-maps.md). A cart's own, verified inputs live in its
/// cart profile, not here.
const List<String> kInputMapFiles = [
  'excar-vendor-default-tfw-p030x.json',
];

/// Keys starting with `_` (`_doc`, `_comment`) are comments, allowed
/// anywhere in an input map.
bool _comment(Object? k) => k is String && k.startsWith('_');

/// The semantic inputs an input map may describe, in display order.
const List<String> kInputIds = [
  'park_brake',
  'brake_pedal',
  'gear_forward',
  'gear_reverse',
  'throttle_switch',
];

/// Human names for [kInputIds].
const Map<String, String> kInputLabels = {
  'park_brake': 'Parking brake',
  'brake_pedal': 'Brake pedal',
  'gear_forward': 'Forward',
  'gear_reverse': 'Reverse',
  'throttle_switch': 'Throttle switch',
};

/// Where one semantic input is read: a controller variable and how its RAW
/// value (the integer in controller memory, before any scale) becomes
/// on/off.
///
/// - [bit] set: on = bit [bit] of the raw value is 1 (bit 0 = LSB; the
///   value is taken as unsigned, so bit 15 of a Word16 works too).
/// - [equals] set: on = raw value == [equals].
/// - neither: on = raw value != 0.
///
/// [activeLow] then inverts the result (allowed with [bit] or neither,
/// never with [equals]: write the value you mean instead).
class InputSource {
  const InputSource(
      {required this.varName,
      this.bit,
      this.equals,
      this.activeLow = false,
      this.verified,
      this.source,
      this.note});

  final String varName;
  final int? bit;
  final int? equals;
  final bool activeLow;

  /// The date this input was checked on a real cart (`YYYY-MM-DD`), or null
  /// when it is not verified (e.g. vendor logic only).
  final String? verified;

  /// Where this entry came from (a wizard report, vendor logic).
  final String? source;
  final String? note;

  bool get isVerified => verified != null;

  /// On/off for a raw reading of [varName].
  bool decode(int raw) {
    final bool on;
    if (bit != null) {
      on = (raw >> bit!) & 1 == 1;
    } else if (equals != null) {
      on = raw == equals;
    } else {
      on = raw != 0;
    }
    return activeLow ? !on : on;
  }

  /// `DISignal bit 14, active-low` style summary.
  String describe() => [
        varName,
        if (bit != null) 'bit $bit',
        if (equals != null) '== $equals',
        if (activeLow) 'active-low',
      ].join(' ');

  static const _fields = {
    'var',
    'bit',
    'equals',
    'activeLow',
    'verified',
    'source',
    'note'
  };

  static InputSource _parse(String where, Object? j) {
    if (j is! Map) throw FormatException('$where: expected an object or null');
    for (final k in j.keys) {
      if (!_fields.contains(k) && !_comment(k)) {
        throw FormatException('$where: unknown field "$k"');
      }
    }
    final v = j['var'];
    if (v is! String || v.isEmpty) {
      throw FormatException('$where: "var" must be a variable name');
    }
    final bit = j['bit'];
    if (bit != null && (bit is! int || bit < 0 || bit > 31)) {
      throw FormatException('$where: "bit" must be an integer 0..31');
    }
    final eq = j['equals'];
    if (eq != null && eq is! int) {
      throw FormatException('$where: "equals" must be an integer (raw value)');
    }
    if (bit != null && eq != null) {
      throw FormatException('$where: "bit" and "equals" are exclusive');
    }
    final low = j['activeLow'] ?? false;
    if (low is! bool) {
      throw FormatException('$where: "activeLow" must be true or false');
    }
    if (low && eq != null) {
      throw FormatException('$where: "activeLow" cannot go with "equals"');
    }
    final ver = j['verified'];
    String? verified;
    if (ver == false || ver == null) {
      verified = null;
    } else if (ver is String && RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(ver)) {
      verified = ver;
    } else {
      throw FormatException(
          '$where: "verified" must be a date (YYYY-MM-DD) or false');
    }
    if (!j.containsKey('verified')) {
      throw FormatException('$where: "verified" is required (date or false)');
    }
    for (final k in ['source', 'note']) {
      if (j[k] != null && j[k] is! String) {
        throw FormatException('$where: "$k" must be text');
      }
    }
    return InputSource(
        varName: v,
        bit: bit as int?,
        equals: eq as int?,
        activeLow: low,
        verified: verified,
        source: j['source'] as String?,
        note: j['note'] as String?);
  }

  Map<String, Object?> toJson() => {
        'var': varName,
        if (bit != null) 'bit': bit,
        if (equals != null) 'equals': equals,
        if (activeLow) 'activeLow': true,
        'verified': verified ?? false,
        if (source != null) 'source': source,
        if (note != null) 'note': note,
      };
}

/// What the dash knows about the connected controller, for matching.
class ControllerIdentityFacts {
  const ControllerIdentityFacts({
    required this.table,
    this.fwId,
    this.fwVer,
    this.configId,
    this.swId,
    this.swVer,
    this.motId,
  });

  final String table;
  final int? fwId, fwVer, configId, swId, swVer, motId;

  /// `3.1` (FWVarsID.FWVarsVer), as the vendor tool shows it.
  String? get firmware => fwId == null || fwVer == null ? null : '$fwId.$fwVer';

  /// `table TFW-P0301 · firmware 3.1 · configuration 149 · software 4`.
  String describe() => [
        'table $table',
        if (firmware != null) 'firmware $firmware',
        if (configId != null) 'configuration $configId',
        if (swId != null) 'software $swId',
      ].join(' · ');
}

/// Identity a map applies to. Every field given must equal the
/// controller's; [table] may list several tables. More fields = more
/// specific.
class InputMapMatch {
  const InputMapMatch(
      {required this.tables,
      this.firmware,
      this.configId,
      this.swId,
      this.swVer,
      this.motId});

  final List<String> tables;
  final String? firmware;
  final int? configId, swId, swVer, motId;

  /// Number of identity fields this match pins (tables count as one).
  int get specificity =>
      1 +
      [firmware, configId, swId, swVer, motId].where((x) => x != null).length;

  bool matches(ControllerIdentityFacts id) =>
      tables.contains(id.table) &&
      (firmware == null || firmware == id.firmware) &&
      (configId == null || configId == id.configId) &&
      (swId == null || swId == id.swId) &&
      (swVer == null || swVer == id.swVer) &&
      (motId == null || motId == id.motId);

  /// `table TFW-P0301 · firmware 3.1 · configuration 149 · software 4`.
  String describe() => [
        'table ${tables.join('/')}',
        if (firmware != null) 'firmware $firmware',
        if (configId != null) 'configuration $configId',
        if (swId != null) 'software $swId',
        if (swVer != null) 'software version $swVer',
        if (motId != null) 'motor $motId',
      ].join(' · ');

  static const _fields = {
    'table',
    'firmware',
    'configId',
    'swId',
    'swVer',
    'motId'
  };

  static InputMapMatch _parse(String where, Object? j) {
    if (j is! Map) throw FormatException('$where: "match" must be an object');
    for (final k in j.keys) {
      if (!_fields.contains(k) && !_comment(k)) {
        throw FormatException('$where: unknown match field "$k"');
      }
    }
    final t = j['table'];
    final List<String> tables;
    if (t is String && t.isNotEmpty) {
      tables = [t];
    } else if (t is List && t.isNotEmpty && t.every((x) => x is String)) {
      tables = t.cast<String>();
    } else {
      throw FormatException(
          '$where: "match.table" must be a table name or a list of them');
    }
    final fw = j['firmware'];
    if (fw != null && (fw is! String || !RegExp(r'^\d+\.\d+$').hasMatch(fw))) {
      throw FormatException('$where: "match.firmware" must look like "3.1"');
    }
    int? n(String k) {
      final v = j[k];
      if (v != null && v is! int) {
        throw FormatException('$where: "match.$k" must be an integer');
      }
      return v as int?;
    }

    return InputMapMatch(
        tables: List.unmodifiable(tables),
        firmware: fw as String?,
        configId: n('configId'),
        swId: n('swId'),
        swVer: n('swVer'),
        motId: n('motId'));
  }
}

/// A per-controller / per-cart description of which controller variable
/// carries each semantic input (park brake, brake pedal, gear, ...).
class InputMap {
  const InputMap({
    required this.id,
    required this.name,
    required this.match,
    required this.inputs,
    this.source,
    this.note,
  });

  final String id;
  final String name;
  final InputMapMatch match;

  /// Input id -> source, or null = not sensed on this cart (the dash hides
  /// it, never guesses). An input missing from the map is unknown and is
  /// likewise not shown.
  final Map<String, InputSource?> inputs;

  /// Where the facts came from (a wizard report, vendor logic).
  final String? source;
  final String? note;

  /// The sources the map names (not-sensed inputs left out).
  Iterable<MapEntry<String, InputSource>> get sensed sync* {
    for (final e in inputs.entries) {
      if (e.value != null) yield MapEntry(e.key, e.value!);
    }
  }

  /// Every input in the map is verified on a real cart (not-sensed counts
  /// as a finding too, so it does not make a map unverified).
  bool get verified =>
      sensed.isNotEmpty && sensed.every((e) => e.value.isVerified);

  /// Controller variables this map reads.
  Set<String> get varNames => {for (final e in sensed) e.value.varName};

  static const _fields = {
    'id',
    'name',
    'match',
    'inputs',
    'source',
    'note',
  };

  /// Strict parse: unknown fields or inputs, malformed sources and bad
  /// identity fields throw [FormatException].
  static InputMap parse(String text) {
    final Object? j;
    try {
      j = jsonDecode(text);
    } on FormatException catch (e) {
      throw FormatException('input map: not JSON (${e.message})');
    }
    return fromJson(j);
  }

  static InputMap fromJson(Object? j) {
    if (j is! Map) throw const FormatException('input map: expected an object');
    final id = j['id'];
    if (id is! String || !RegExp(r'^[a-z0-9][a-z0-9._-]*$').hasMatch(id)) {
      throw const FormatException(
          'input map: "id" must be lower-case letters, digits, . _ -');
    }
    final where = 'input map $id';
    for (final k in j.keys) {
      if (!_fields.contains(k) && !_comment(k)) {
        throw FormatException('$where: unknown field "$k"');
      }
    }
    final name = j['name'];
    if (name is! String || name.isEmpty) {
      throw FormatException('$where: "name" is required');
    }
    for (final k in ['source', 'note']) {
      if (j[k] != null && j[k] is! String) {
        throw FormatException('$where: "$k" must be text');
      }
    }
    final match = InputMapMatch._parse(where, j['match']);
    final ins = j['inputs'];
    if (ins is! Map || ins.isEmpty) {
      throw FormatException('$where: "inputs" must be a non-empty object');
    }
    final inputs = <String, InputSource?>{};
    if (ins.keys.every(_comment)) {
      throw FormatException('$where: "inputs" must be a non-empty object');
    }
    for (final e in ins.entries) {
      final k = e.key as String;
      if (_comment(k)) continue;
      if (!kInputIds.contains(k)) {
        throw FormatException('$where: unknown input "$k" '
            '(known: ${kInputIds.join(', ')})');
      }
      inputs[k] =
          e.value == null ? null : InputSource._parse('$where.$k', e.value);
    }
    return InputMap(
        id: id,
        name: name,
        match: match,
        inputs: Map.unmodifiable(inputs),
        source: j['source'] as String?,
        note: j['note'] as String?);
  }

  /// Problems with this map on [table]: a variable the table lacks, or a
  /// bit beyond the variable's width. Empty = usable.
  List<String> problemsOn(VarTable table) => [
        for (final e in sensed)
          if (!table.contains(e.value.varName))
            '${e.key}: ${e.value.varName} is not in ${table.name}'
          else if (e.value.bit != null &&
              e.value.bit! >= table[e.value.varName].size * 8)
            // ignore: no_adjacent_strings_in_list -- one message, two lines.
            '${e.key}: bit ${e.value.bit} is beyond ${e.value.varName} '
                '(${table[e.value.varName].size * 8} bits)',
      ];
}

/// Where the active map came from.
enum InputMapOrigin {
  /// The cart profile's own inputs (checked on this cart).
  cartProfile,

  /// A shipped vendor-default map (ExCarLIVE logic, unverified).
  vendorDefault,
}

/// The selected map, where it came from, and why the cart profile's inputs
/// were not used (when it has some).
class InputMapSelection {
  const InputMapSelection(this.map, this.origin, {this.mismatch});

  /// Null when nothing fits the connected controller.
  final InputMap? map;
  final InputMapOrigin? origin;

  /// The cart profile names a different controller (or its inputs do not
  /// fit the connected table): its inputs are not used.
  final String? mismatch;
}

/// Picks the input map for [identity]: the cart profile's [cart] map when
/// the controller matches its expected identity and its variables exist in
/// [table]; otherwise the most specific of [defaults] that fits (ties:
/// lowest id), with [InputMapSelection.mismatch] saying why the cart's was
/// not used. Pure; no I/O.
InputMapSelection selectInputMap(
    {InputMap? cart,
    required List<InputMap> defaults,
    required ControllerIdentityFacts identity,
    required VarTable table}) {
  String? mismatch;
  if (cart != null) {
    if (!cart.match.matches(identity)) {
      mismatch = 'The cart profile expects ${cart.match.describe()}; '
          'this controller is ${identity.describe()}';
    } else {
      final p = cart.problemsOn(table);
      if (p.isEmpty) return InputMapSelection(cart, InputMapOrigin.cartProfile);
      mismatch = "The cart profile's inputs do not fit ${table.name}: "
          '${p.join('; ')}';
    }
  }
  final fits = [
    for (final m in defaults)
      if (m.match.matches(identity) && m.problemsOn(table).isEmpty) m
  ]..sort((a, b) {
      final s = b.match.specificity.compareTo(a.match.specificity);
      return s != 0 ? s : a.id.compareTo(b.id);
    });
  final m = fits.firstOrNull;
  return InputMapSelection(m, m == null ? null : InputMapOrigin.vendorDefault,
      mismatch: mismatch);
}
