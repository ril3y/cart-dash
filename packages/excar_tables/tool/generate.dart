// Generates the slim table assets from the vendor tables recovered in the
// bintelli-excar workbench.
//
//   dart run tool/generate.dart [--excar-root ../../../bintelli-excar]
//
// Reads  <root>/protocol/vartables_excarlive/TFW-P030x_VarTable.{parameters,faults}.json
//        (+ <root>/protocol/vartables/ ICONLive copies, as fault-label fallback)
// Writes assets/tables/TFW-P030x.json, assets/faults/TFW-P030x.json,
//        assets/manifest.json (source path + sha256 of every input and output).
//
// Semantics follow bintelli-excar/python/excar/vartable.py exactly: rows
// without ram_addr/len are skipped, the first row of a name wins, decimals =
// int(float(format)) % 10, "n:LABEL" lines in the UNIT column become labels.
// Every scale/min/max formula is parsed with the Dart evaluator here, so a
// table that cannot be evaluated fails generation.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:excar_tables/excar_tables.dart';

const tables = [
  'TFW-P0300',
  'TFW-P0301',
  'TFW-P0302',
  'TFW-P0303',
  'TFW-P0304'
];

void main(List<String> args) {
  var root = '../../../bintelli-excar';
  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--excar-root' && i + 1 < args.length) root = args[++i];
  }
  final rootDir = Directory(root).absolute;
  if (!rootDir.existsSync()) {
    stderr.writeln('excar root not found: ${rootDir.path}');
    exit(2);
  }
  final excarDir = '${rootDir.path}/protocol/vartables_excarlive';
  final iconDir = '${rootDir.path}/protocol/vartables';
  final manifest = <String, Object>{
    'generator': 'packages/excar_tables/tool/generate.dart',
    'rules': 'bintelli-excar/python/excar/vartable.py + faults.py semantics',
    'tables': <String, Object>{},
  };
  const enc = JsonEncoder.withIndent(null);

  for (final t in tables) {
    final pFile = File('$excarDir/${t}_VarTable.parameters.json');
    final fFile = File('$excarDir/${t}_VarTable.faults.json');
    final pBytes = pFile.readAsBytesSync();
    final fBytes = fFile.readAsBytesSync();
    final pSha = sha256.convert(pBytes).toString();
    final fSha = sha256.convert(fBytes).toString();

    final vars = slimVars(jsonDecode(utf8.decode(pBytes)) as List);
    final varJson = enc.convert({
      'table': t,
      'source': rel(pFile.path, rootDir.path),
      'sha256': pSha,
      'vars': [for (final v in vars) v.toJson()],
    });
    _write('assets/tables/$t.json', varJson);

    final rows = slimFaults(jsonDecode(utf8.decode(fBytes)) as List);
    final iconFile = File('$iconDir/${t}_VarTable.faults.json');
    var fallback = <FaultDef>[];
    String? iconSha;
    if (iconFile.existsSync()) {
      final b = iconFile.readAsBytesSync();
      iconSha = sha256.convert(b).toString();
      fallback =
          fallbackRows(rows, slimFaults(jsonDecode(utf8.decode(b)) as List));
    }
    final faultJson = enc.convert({
      'table': t,
      'source': rel(fFile.path, rootDir.path),
      'sha256': fSha,
      if (iconSha != null) 'fallbackSource': rel(iconFile.path, rootDir.path),
      if (iconSha != null) 'fallbackSha256': iconSha,
      'rows': [for (final r in rows) r.toJson()],
      'fallback': [for (final r in fallback) r.toJson()],
    });
    _write('assets/faults/$t.json', faultJson);

    (manifest['tables'] as Map<String, Object>)[t] = {
      'parameters': {
        'source': rel(pFile.path, rootDir.path),
        'sourceSha256': pSha,
        'sourceBytes': pBytes.length,
        'output': 'assets/tables/$t.json',
        'outputSha256': sha256.convert(utf8.encode(varJson)).toString(),
        'outputBytes': utf8.encode(varJson).length,
        'vars': vars.length,
      },
      'faults': {
        'source': rel(fFile.path, rootDir.path),
        'sourceSha256': fSha,
        if (iconSha != null) 'fallbackSource': rel(iconFile.path, rootDir.path),
        if (iconSha != null) 'fallbackSha256': iconSha,
        'output': 'assets/faults/$t.json',
        'outputSha256': sha256.convert(utf8.encode(faultJson)).toString(),
        'rows': rows.length,
        'fallbackRows': fallback.length,
      },
    };
    stdout.writeln('$t: ${vars.length} vars (${pBytes.length} -> '
        '${utf8.encode(varJson).length} B), ${rows.length} faults '
        '(+${fallback.length} fallback)');
  }
  _write('assets/manifest.json',
      const JsonEncoder.withIndent('  ').convert(manifest));
}

String rel(String path, String root) {
  final r = Directory(root).absolute.path;
  final name = r.split('/').where((s) => s.isNotEmpty).last;
  return path.startsWith(r) ? '$name${path.substring(r.length)}' : path;
}

void _write(String path, String text) {
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsStringSync('$text\n');
}

int? pyInt(Object? v) {
  if (v == null) return null;
  if (v is int) return v;
  if (v is double) return v.isFinite ? v.truncate() : null;
  final d = double.tryParse(v.toString().trim());
  return d == null || !d.isFinite ? null : d.truncate();
}

/// vartable.py parse_labels.
Map<int, String>? parseLabels(Object? text) {
  if (text == null) return null;
  final s = text.toString();
  if (!s.contains(':')) return null;
  final out = <int, String>{};
  for (final line in s.replaceAll('\r', '').split('\n')) {
    if (line.trim().isEmpty) continue;
    final i = line.indexOf(':');
    if (i < 0) return null;
    final k = pyInt(line.substring(0, i).trim());
    if (k == null) return null;
    out[k] = line.substring(i + 1).trim();
  }
  return out.isEmpty ? null : out;
}

List<int>? allowedValues(Object? e) {
  if (e == null || e.toString().isEmpty) return null;
  final vals = e.toString().split(';').map(pyInt).toList();
  return vals.any((v) => v == null) ? null : vals.cast<int>();
}

Object? cell(Object? v) {
  if (v == null) return null;
  if (v is num) return v;
  final s = v.toString().trim();
  if (s.isEmpty || s == '-') return null;
  final n = num.tryParse(s);
  if (n != null) return n;
  Formula.parse(s); // must parse, or generation fails
  return s;
}

const _sizes = {
  'UWord16': 2,
  'Word16': 2,
  'Frac16': 2,
  'UWord32': 4,
  'Word32': 4,
  'Frac32': 4,
  'acc32_t': 4,
  'UWord8': 1,
  'Word8': 1,
};

List<VarDef> slimVars(List<Object?> entries) {
  final seen = <String>{};
  final out = <VarDef>[];
  for (final e in entries.cast<Map<String, dynamic>>()) {
    final addr = e['ram_addr'];
    final len = pyInt(e['len']);
    if (addr == null || len == null || len == 0) continue;
    final name = e['var_name'] as String;
    if (!seen.add(name)) continue;
    final type = (e['type'] as String?) ?? 'UWord16';
    final size = len;
    if (_sizes.containsKey(type) && _sizes[type] != size) {
      throw StateError('$name: type $type but len $size');
    }
    final labels = parseLabels(e['unit']);
    final scale = e['scale_formula'];
    final scaleStr = scale?.toString();
    if (scaleStr != null &&
        scaleStr.trim().isNotEmpty &&
        scaleStr.trim() != '-') {
      Formula.parse(scaleStr.trim());
    }
    final f = pyInt(e['format']);
    out.add(VarDef(
      name: name,
      addr: pyInt(addr)!,
      type: type,
      size: size,
      scaleFormula: scaleStr,
      unit: labels == null ? e['unit'] as String? : null,
      min: cell(e['min']),
      max: cell(e['max']),
      decimals: f == null ? null : f % 10,
      displayName: e['display_name'] as String?,
      labels: labels,
      allowedValues: allowedValues(e['enum']),
      special: e['special'] as String?,
      group: _str(e['group']),
      help: _str(e['description']),
      retained: _str(e['retain'])?.toUpperCase() == 'Y',
      concealed: _str(e['conceal'])?.toUpperCase() == 'Y',
      showIf: _str(e['is_display']),
    ));
  }
  return out;
}

String? _str(Object? v) {
  final s = v?.toString().trim();
  return s == null || s.isEmpty ? null : s;
}

/// faults.py load_fault_table: keyed by code, the last row wins.
List<FaultDef> slimFaults(List<Object?> rows) {
  final byCode = <int, FaultDef>{};
  for (final r in rows.cast<Map<String, dynamic>>()) {
    final code = r['code'] as int;
    byCode[code] = FaultDef(
      code: code,
      name: (r['Name'] as String?) ?? 'unknown_$code',
      faultIndex: pyInt(r['FaultIndex']),
      alarmIndex: pyInt(r['AlarmIndex']),
      effect: _str(r['EffectOfFault']),
      remedy: _str(r['Remedy']),
      setClear: _str(r['SetClearConditions']),
    );
  }
  return byCode.values.toList();
}

/// ICONLive rows labelling bits the ExCarLIVE table leaves undefined.
List<FaultDef> fallbackRows(List<FaultDef> primary, List<FaultDef> icon) {
  final fi = {
    for (final r in primary)
      if (r.faultIndex != null) r.faultIndex
  };
  final ai = {
    for (final r in primary)
      if (r.alarmIndex != null) r.alarmIndex
  };
  return [
    for (final r in icon)
      if ((r.faultIndex != null && !fi.contains(r.faultIndex)) ||
          (r.alarmIndex != null && !ai.contains(r.alarmIndex)))
        r
  ];
}
