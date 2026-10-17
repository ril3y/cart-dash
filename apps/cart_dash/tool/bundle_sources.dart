import 'dart:convert';
import 'dart:io';

import 'package:cart_core/cart_core.dart';

/// `CartAssets.bundleFiles` resolved to files on disk through
/// `.dart_tool/package_config.json` (works under `flutter test`, where
/// `Isolate.resolvePackageUri` is unavailable). Run from the app directory.
Map<String, String> bundleSources() {
  final cfgFile = File('.dart_tool/package_config.json');
  final cfg = jsonDecode(cfgFile.readAsStringSync()) as Map<String, dynamic>;
  final roots = <String, Uri>{
    for (final p in (cfg['packages'] as List).cast<Map<String, dynamic>>())
      p['name'] as String: cfgFile.absolute.uri.resolve(_dir(p['rootUri'])),
  };
  return {
    for (final e in CartAssets.bundleFiles.entries)
      e.key: roots[e.value.$1]!.resolve(e.value.$2).toFilePath(),
  };
}

String _dir(Object? rootUri) {
  final s = rootUri as String;
  return s.endsWith('/') ? s : '$s/';
}
