import 'dart:convert';

import 'fault_table.dart';
import 'input_map.dart';
import 'var_table.dart';

/// Reads a text asset by its path relative to this package's `assets/`
/// directory (e.g. `tables/TFW-P0301.json`). In Flutter:
/// `(p) => rootBundle.loadString('packages/excar_tables/assets/$p')`.
typedef AssetReader = Future<String> Function(String relativePath);

/// Loads (and caches) the generated table assets.
class ExcarTableStore {
  ExcarTableStore(this._read);

  final AssetReader _read;
  final _vars = <String, VarTable>{};
  final _faults = <String, FaultTable>{};
  Map<String, String>? _dash;

  static String varTablePath(String table) => 'tables/$table.json';
  static String faultTablePath(String table) => 'faults/$table.json';
  static const dashMapPath = 'dash_map.json';
  static const manifestPath = 'manifest.json';

  Future<VarTable> varTable(String table) async =>
      _vars[table] ??= VarTable.parse(await _read(varTablePath(table)));

  Future<FaultTable> faultTable(String table) async =>
      _faults[table] ??= FaultTable.parse(await _read(faultTablePath(table)));

  static String inputMapPath(String file) => 'input_maps/$file';

  List<InputMap>? _inputMaps;

  /// Every shipped input map ([kInputMapFiles]), strictly parsed.
  Future<List<InputMap>> inputMaps() async => _inputMaps ??= List.unmodifiable([
        for (final f in kInputMapFiles)
          InputMap.parse(await _read(inputMapPath(f))),
      ]);

  /// Semantic key -> variable name (e.g. `pack_v` -> `DCVoltage`).
  Future<Map<String, String>> dashMap() async {
    if (_dash != null) return _dash!;
    final j = jsonDecode(await _read(dashMapPath)) as Map<String, dynamic>;
    return _dash = (j['keys'] as Map<String, dynamic>).cast<String, String>();
  }
}
