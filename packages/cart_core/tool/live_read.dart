// Reads the real controller through tools/excar_tcp_bridge.py (read-only
// whitelist) and prints every controller signal, then the fault and alarm
// history. The charger side stays on the simulator and is not printed.
//
//   dart run tool/live_read.dart [seconds]   (bridge on 127.0.0.1:5331)
import 'dart:async';

import 'package:cart_core/cart_core.dart';
import 'package:cart_core/io.dart';

Future<void> main(List<String> args) async {
  final seconds = args.isEmpty ? 10 : int.parse(args[0]);
  final core = CartCore.create(
      config: const SourceConfig(excar: SourceMode.bridge),
      assets: await loadPackageAssets(),
      bridgeConnector: tcpBridgeConnector);
  core.start();
  final bus = core.bus;

  String show(Object? v) => v is double ? v.toStringAsFixed(2) : '$v';
  for (var i = 1; i <= seconds; i++) {
    await Future<void>.delayed(const Duration(seconds: 1));
    final snap = bus.snapshot();
    final keys = snap.keys.where((k) => !k.startsWith('charger.')).toList()
      ..sort();
    print('--- ${i}s');
    for (final k in keys) {
      final s = snap[k]!;
      print('  $k = ${show(s.value)}${s.isStale ? ' (stale)' : ''}');
    }
  }

  try {
    final h = await core.readFaultHistory();
    print('=== fault history (${h.faults.length}) read ${h.readAt}');
    for (final e in h.faults) {
      print('  ${e.code} ${e.info?.name ?? '?'} @ ${e.runtimeSeconds ~/ 3600}h'
          '${(e.runtimeSeconds % 3600) ~/ 60}m  ${e.info?.effect ?? ''}');
    }
    print('=== alarm history (${h.alarms.length})');
    for (final e in h.alarms) {
      print('  ${e.code} ${e.info?.name ?? '?'} @ ${e.runtimeSeconds ~/ 3600}h'
          '${(e.runtimeSeconds % 3600) ~/ 60}m  ${e.info?.effect ?? ''}');
    }
  } on Object catch (e) {
    print('fault history: $e');
  }
  await core.stop();
}
