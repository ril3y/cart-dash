// Copies the data files cart_core needs (EXCAR tables, fault tables, the
// controller simulator seed) into assets/excar/ so Flutter can bundle them.
// Sources: CartAssets.bundleFiles, resolved via the package config.
//
//   dart run tool/sync_assets.dart
//
// test/bundled_assets_test.dart fails when a copy drifts from its source.
import 'dart:io';

import 'bundle_sources.dart';

Future<void> main() async {
  final src = bundleSources();
  for (final e in src.entries) {
    final out = File('assets/excar/${e.key}');
    out.parent.createSync(recursive: true);
    File(e.value).copySync(out.path);
    stdout.writeln('${e.key} <- ${e.value}');
  }
}
