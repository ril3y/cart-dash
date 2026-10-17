import 'dart:async';

import 'package:cart_core/cart_core.dart';

/// Controllable clock shared by a simulator scenario and a source.
class FakeClock {
  final DateTime start = DateTime.utc(2026, 10, 17, 12);
  Duration elapsed = Duration.zero;
  DateTime now() => start.add(elapsed);
  void advance(Duration d) => elapsed += d;
}

/// Polls [cond] until true or [timeout].
Future<void> waitFor(bool Function() cond,
    {Duration timeout = const Duration(seconds: 5),
    String what = 'condition'}) async {
  final end = DateTime.now().add(timeout);
  while (!cond()) {
    if (DateTime.now().isAfter(end)) {
      throw TimeoutException('waiting for $what');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

extension BusRead on VehicleBus {
  Object? value(String key) => latest(key)?.value;
  double? number(String key) => latest(key)?.asDouble;
  String? text(String key) => latest(key)?.asString;
}
