// Parity fixture from BattleMesh 2.0 (BM2): battlemesh2/app/test/session/fake_clock.dart
// at commit c63d0f1. Kept as close to the original as the port allows, so
// drift from BM2 shows up as a failing test here.
/// Manually advanced clock for session tests — no real 3 s sleeps.
library;

import 'dart:async';

import 'package:bm2_client/session/session_clock.dart';

class _FakeTimer implements TimerHandle {
  DateTime due;
  final void Function() callback;
  bool cancelled = false;

  _FakeTimer(this.due, this.callback);

  @override
  void cancel() => cancelled = true;

  @override
  bool get isActive => !cancelled;
}

/// Fires timers only when [advance] is called. Between individual firings the
/// real event queue is pumped so async work chained off a timer callback
/// (command completions, MockTransport emissions) settles before the next
/// timer fires — mirroring real interleaving without wall-clock cost.
class FakeClock implements SessionClock {
  DateTime _now = DateTime(2026, 1, 1);
  final List<_FakeTimer> _timers = [];

  @override
  DateTime now() => _now;

  @override
  TimerHandle start(Duration duration, void Function() callback) {
    final timer = _FakeTimer(_now.add(duration), callback);
    _timers.add(timer);
    return timer;
  }

  /// Advances fake time by [duration], firing every due timer in due order
  /// (timers scheduled by fired callbacks fire too when they land inside the
  /// window), pumping the event queue between firings.
  Future<void> advance(Duration duration) async {
    final target = _now.add(duration);
    while (true) {
      _timers.removeWhere((t) => t.cancelled);
      _FakeTimer? next;
      for (final t in _timers) {
        if (!t.due.isAfter(target) &&
            (next == null || t.due.isBefore(next.due))) {
          next = t;
        }
      }
      if (next == null) break;
      _now = next.due;
      _timers.remove(next);
      if (!next.cancelled) next.callback();
      await pumpEventQueue2();
    }
    _now = target;
    await pumpEventQueue2();
  }
}

/// Pumps the real event queue enough turns for chained microtasks and
/// zero-duration timers (MockTransport's emit chain) to settle.
Future<void> pumpEventQueue2({int turns = 40}) async {
  for (var i = 0; i < turns; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Polls [condition] across event-queue turns; fails the test if it never
/// becomes true. Never waits wall-clock time beyond zero-duration turns.
Future<void> waitUntil(bool Function() condition, {int turns = 800}) async {
  for (var i = 0; i < turns; i++) {
    if (condition()) return;
    await Future<void>.delayed(Duration.zero);
  }
  if (!condition()) {
    throw StateError('waitUntil: condition never became true');
  }
}
