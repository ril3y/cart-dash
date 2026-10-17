/// dart:io helpers (desktop tools and tests; Flutter apps use rootBundle).
library;

import 'dart:io';
import 'dart:isolate';

import 'src/store.dart';

/// An [ExcarTableStore] reading from an `assets/` directory on disk.
ExcarTableStore directoryTableStore(String assetsDir) =>
    ExcarTableStore((p) => File('$assetsDir/$p').readAsString());

/// The `assets/` directory of this package, resolved through the package
/// config (works from any package that depends on excar_tables).
Future<String> packageAssetsDir() async {
  final uri = await Isolate.resolvePackageUri(
      Uri.parse('package:excar_tables/excar_tables.dart'));
  if (uri == null) throw StateError('package:excar_tables not resolvable');
  return File.fromUri(uri).parent.parent.uri.resolve('assets').toFilePath();
}

/// Store over this package's own assets.
Future<ExcarTableStore> packageTableStore() async =>
    directoryTableStore(await packageAssetsDir());
