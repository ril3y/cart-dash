import 'dart:async';

import 'package:cart_dash/src/battery/battery_store.dart';
import 'package:cart_dash/src/log/session_log.dart';
import 'package:cart_log/cart_log.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

class _CheckpointOnStop extends FakeBackend {
  _CheckpointOnStop(this.writer);
  final LeasedLogStore writer;
  final release = Completer<void>();

  @override
  Future<void> dispose() async {
    await release.future;
    await LogBatteryStore(writer).write({'soc': 42});
    await super.dispose();
  }
}

/// Counts closes of the log file.
class _Counted extends MemoryLogStore {
  int closes = 0;

  @override
  void close() => closes++;
}

final t0 = DateTime.utc(2026, 12, 15, 9);

SessionRecord _trip(int minute) => SessionRecord(
    type: SessionTypes.trip,
    sim: false,
    startedAt: t0.add(Duration(minutes: minute)),
    lastSeenAt: t0.add(Duration(minutes: minute + 1)));

void main() {
  testWidgets('the file stays open for the final estimator checkpoint',
      (tester) async {
    final store = _Counted();
    final log = SessionLog(store);
    final backend = _CheckpointOnStop(log.writer);
    final dash = controllerFor(backend, sessionLog: log);
    dash.dispose();
    expect(store.closes, 0);
    backend.release.complete();
    await tester.pump();
    expect(store.packState()['estimate'], '{"soc":42}');
    expect(store.closes, 1);
  });

  // Review 2026-12-15 (Codex): the file has one owner, the session log.
  test('the last session log closes the store, once', () {
    final store = _Counted();
    SessionLog(store, clock: () => t0).dispose();
    expect(store.closes, 1);
  });

  test('a log replaced on the same store leaves it open for the new one', () {
    final store = _Counted();
    final old = SessionLog(store, clock: () => t0);
    final replacement = SessionLog(store, clock: () => t0);
    old.dispose(closeStore: false);
    expect(store.closes, 0);
    expect(() => old.writer.insertSession(_trip(0)), throwsA(isA<StaleLease>()),
        reason: 'the replacement took the lease');
    replacement.writer.insertSession(_trip(1));
    expect(store.sessions(SessionTypes.trip, sim: false), hasLength(1));
    replacement.dispose();
    expect(store.closes, 1);
  });
}
