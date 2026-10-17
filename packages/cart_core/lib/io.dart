/// dart:io helpers: assets from the package directories and the TCP bridge.
/// Flutter apps load the same assets with `rootBundle` instead.
library;

import 'package:excar_driver/io.dart';
import 'package:excar_tables/io.dart';

import 'src/cart_core.dart';

/// Tables from `excar_tables/assets`, the simulator seed from
/// `excar_driver/assets/sim`.
Future<CartAssets> loadPackageAssets() async => CartAssets(
      tables: await packageTableStore(),
      simSeedJson: await readDriverAsset(kDefaultSimSeed),
    );

/// Connects to `tools/excar_tcp_bridge.py` (default port 5331).
Future<TcpSerialLink> tcpBridgeConnector(String host, int port) =>
    TcpSerialLink.connect(host, port: port);
