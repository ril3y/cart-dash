// Ported from BattleMesh 2.0 (BM2): battlemesh2/app/lib/session/session_clock.dart
// at commit c63d0f1 (read-only port for Cart Dash; see
// packages/bm2_client/README.md for what changed and why).
/// Injectable time source for the session layer.
///
/// Plan §11 tests exercise the 3 s command timeout, the 15 s BOOT_WAIT budget,
/// the 2 s wake-probe quiet window, the 1/2/5 s reconnect ladder, and the 10 s
/// poll cadence — none of which may cost real wall-clock time in tests. Every
/// session-layer timer therefore goes through [SessionClock]; tests inject a
/// manual clock and advance it explicitly.
///
/// LAYER 2 — pure Dart, no Flutter/plugin/DB imports (plan §3 hard rule).
library;

import 'dart:async';

/// A cancelable handle to a one-shot timer started via [SessionClock.start].
abstract interface class TimerHandle {
  void cancel();
  bool get isActive;
}

/// Time source + one-shot timer factory. [SystemClock] is the production
/// implementation; tests provide a manually advanced fake.
abstract interface class SessionClock {
  DateTime now();

  /// Starts a one-shot timer that fires [callback] after [duration].
  TimerHandle start(Duration duration, void Function() callback);
}

/// Real wall-clock implementation backed by [Timer].
class SystemClock implements SessionClock {
  const SystemClock();

  @override
  DateTime now() => DateTime.now();

  @override
  TimerHandle start(Duration duration, void Function() callback) =>
      _SystemTimerHandle(Timer(duration, callback));
}

class _SystemTimerHandle implements TimerHandle {
  final Timer _timer;
  _SystemTimerHandle(this._timer);

  @override
  void cancel() => _timer.cancel();

  @override
  bool get isActive => _timer.isActive;
}
