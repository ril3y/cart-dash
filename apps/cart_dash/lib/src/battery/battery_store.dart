import 'dart:convert';

import 'package:cart_core/cart_core.dart';
import 'package:cart_log/cart_log.dart';

/// The battery estimator and the charger's counter have different lifetimes:
/// a new charger can keep the pack estimate but must establish its own counter.
class LogBatteryStore implements BatteryCheckpointStore {
  LogBatteryStore(this.writer);

  final LeasedLogStore writer;

  static Map<String, String?> encode(Map<String, Object?> state) {
    final estimate = Map.of(state);
    final baseline = {
      for (final key in ['chargerAh', 'chargeAhSource'])
        if (estimate.containsKey(key)) key: estimate.remove(key),
    };
    return {
      'estimate': jsonEncode(estimate),
      'chargeBaseline': baseline.isEmpty ? null : jsonEncode(baseline),
    };
  }

  @override
  Future<Map<String, Object?>?> read() async {
    final saved = writer.packState();
    final raw = saved['estimate'];
    if (raw == null) return null;
    return {
      ...jsonDecode(raw) as Map<String, dynamic>,
      if (saved['chargeBaseline'] case final baseline?)
        ...jsonDecode(baseline) as Map<String, dynamic>,
    };
  }

  @override
  Future<void> write(Map<String, Object?> state) async =>
      writeCheckpoint(state);

  @override
  void writeCheckpoint(Map<String, Object?> state) =>
      writer.putPackState(encode(state));
}
