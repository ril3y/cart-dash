import 'package:cart_dash/src/log/session_log.dart';
import 'package:cart_log/cart_log.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final t0 = DateTime.utc(2026, 12, 15, 9);
  testWidgets('pre-replacement sync times out when the backend has no charger',
      (tester) async {
    final old = SessionLog.memory(clock: () => t0);
    addTearDown(old.dispose);
    HistoryPullResult? result;
    final sync = old
        .syncChargerHistoryNow(timeout: const Duration(seconds: 3))
        .then((r) => result = r);
    await tester.pump(const Duration(seconds: 2));
    expect(result, isNull);
    await tester.pump(const Duration(seconds: 1));
    expect(await sync, HistoryPullResult.timedOut);
  });

  test(
      'replacement rebuilds the production detectors under the new lease and preserves their settings',
      () {
    final store = MemoryLogStore();
    var verified = false;
    final old = SessionLog(store,
        clock: () => t0,
        invertPackCurrent: true,
        clockConfirmed: () => verified)
      ..tripKeepMeters = 120;
    final next = old.replacement();
    old.dispose(closeStore: false);
    addTearDown(next.dispose);
    final opened = SessionRecord(
        type: SessionTypes.trip, sim: false, startedAt: t0, lastSeenAt: t0);
    expect(next.aligned(opened).lastSeenAt, t0, reason: 'same dash clock');
    expect(next.legacy.invertPackCurrent, isTrue);
    expect(next.tripKeepMeters, 120);
    final charge = next.recorder.detectors.whereType<ChargeDetector>().single;
    expect(charge.clockConfirmed!(), isFalse);
    verified = true;
    expect(charge.clockConfirmed!(), isTrue);
    expect(() => old.writer.insertSession(opened), throwsA(isA<StaleLease>()));
  });
}
