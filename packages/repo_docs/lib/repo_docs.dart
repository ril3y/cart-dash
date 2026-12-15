/// Keeps docs/reference honest. `dart run tool/gen_docs.dart` rewrites the
/// generated blocks; the tests fail when a block is stale, a dart-define is
/// undocumented, or a doc names a repo path that does not exist.
library;

import 'dart:io';

import 'src/bus_tables.dart';
import 'src/markers.dart';
import 'src/repo_scan.dart';

export 'src/bus_tables.dart';
export 'src/markers.dart';
export 'src/repo_scan.dart';

/// The cart-dash checkout: the nearest folder up from [from] (default: the
/// current one) that holds `packages/vehicle_bus`.
Directory findRepoRoot([Directory? from]) {
  var d = (from ?? Directory.current).absolute;
  while (true) {
    if (Directory('${d.path}/packages/vehicle_bus').existsSync()) return d;
    final up = d.parent;
    if (up.path == d.path) {
      throw StateError('not inside the cart-dash repo: ${Directory.current}');
    }
    d = up;
  }
}

/// One generated block: the repo-relative file, its marker name, and what
/// belongs between the markers.
typedef GeneratedBlock = ({String file, String name, String body});

List<GeneratedBlock> generatedBlocks(Directory root) => [
      (
        file: 'docs/reference/bus-keys.md',
        name: 'bus-keys',
        body: busKeysTable()
      ),
      (file: 'docs/reference/scopes.md', name: 'scopes', body: scopesTable()),
      (
        file: 'docs/reference/packages.md',
        name: 'packages',
        body: packagesTable(root)
      ),
    ];

/// Every file whose generated blocks are out of date, with its new text.
Map<String, String> regenerate(Directory root) {
  final texts = <String, String>{};
  for (final b in generatedBlocks(root)) {
    final f = File('${root.path}/${b.file}');
    final text = texts[b.file] ?? f.readAsStringSync();
    texts[b.file] = replaceGenerated(text, b.name, b.body);
  }
  return {
    for (final e in texts.entries)
      if (File('${root.path}/${e.key}').readAsStringSync() != e.value)
        e.key: e.value
  };
}
