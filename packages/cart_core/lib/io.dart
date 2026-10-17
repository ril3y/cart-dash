/// dart:io helpers: assets from the package directories and the TCP bridge.
/// Flutter apps load the same assets with `rootBundle` instead.
library;

import 'dart:io';
import 'dart:isolate';

import 'package:excar_driver/excar_driver.dart' show SerialLink;
import 'package:excar_driver/io.dart';
import 'package:excar_tables/io.dart';

import 'src/cart_core.dart';

/// Tables from `excar_tables/assets`, the simulator seed from
/// `excar_driver/assets/sim`.
Future<CartAssets> loadPackageAssets() async => CartAssets(
      tables: await packageTableStore(),
      simSeedJson: await readDriverAsset(kDefaultSimSeed),
    );

/// Connects to `tools/excar_tcp_bridge.py` (default port 5331). Opaque:
/// pass it to `CartCore.create(bridgeConnector: ...)`; there is no way to get
/// the link itself from it.
const BridgeConnector tcpBridgeConnector = BridgeConnector(_connectTcp);

Future<SerialLink> _connectTcp(String host, int port) =>
    TcpSerialLink.connect(host, port: port);

/// `CartAssets.bundleFiles` resolved to files on disk:
/// bundle path -> absolute source path (for the app's asset sync tool).
Future<Map<String, String>> bundledAssetSources() async {
  final tablesAssets = await packageAssetsDir();
  final out = <String, String>{};
  for (final e in CartAssets.bundleFiles.entries) {
    final (pkg, path) = e.value;
    final base = switch (pkg) {
      'excar_tables' => Directory(tablesAssets).parent.path,
      'excar_driver' => await _driverDir(),
      _ => throw StateError('unknown package $pkg'),
    };
    out[e.key] = '$base/$path';
  }
  return out;
}

Future<String> _driverDir() async {
  final uri = await Isolate.resolvePackageUri(
      Uri.parse('package:excar_driver/excar_driver.dart'));
  if (uri == null) throw StateError('package:excar_driver not resolvable');
  return File.fromUri(uri).parent.parent.path;
}
