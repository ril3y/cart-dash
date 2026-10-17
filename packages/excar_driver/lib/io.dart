/// dart:io parts: the TCP bridge link and asset helpers for desktop/tests.
library;

import 'dart:io';
import 'dart:isolate';

export 'src/links/tcp_link.dart';

/// Default simulator seed (owner's controller, 2026-10-17).
const String kDefaultSimSeed = 'assets/sim/cm7-2026-10-17.seed.json';

/// Reads a file from this package's directory (resolved via the package
/// config). Flutter apps use `rootBundle.loadString('packages/excar_driver/...')`.
Future<String> readDriverAsset(String relativePath) async {
  final uri = await Isolate.resolvePackageUri(
      Uri.parse('package:excar_driver/excar_driver.dart'));
  if (uri == null) throw StateError('package:excar_driver not resolvable');
  return File.fromUri(uri.resolve('../$relativePath')).readAsString();
}
