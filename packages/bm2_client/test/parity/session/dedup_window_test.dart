// Parity fixture from BattleMesh 2.0 (BM2): battlemesh2/app/test/session/dedup_window_test.dart
// at commit c63d0f1. Kept as close to the original as the port allows, so
// drift from BM2 shows up as a failing test here.
/// DedupWindow suite (plan §11 row 6): bucket fallback; reboot reset (the
/// same body after a reboot must NOT dedup).
library;

import 'package:bm2_client/protocol/models.dart';
import 'package:bm2_client/session/dedup_window.dart';
import 'package:test/test.dart';

InboundMsg msg(
  String src,
  String body,
  DateTime at, {
  InboundKind kind = InboundKind.dm,
}) {
  return InboundMsg(
    kind: kind,
    src: NodeId.parse(src),
    body: body,
    receivedAt: at,
  );
}

void main() {
  const peerA = '5D8914F85D8914F8';
  const peerB = '89E2397189E23971';

  // Anchor inside a bucket: bucket = 5 s, so pick a time well clear of a
  // boundary and step within/without it explicitly.
  final t0 = DateTime.fromMillisecondsSinceEpoch(1000000000000); // bucket edge
  final inBucket = t0.add(const Duration(seconds: 1));

  late DedupWindow window;

  setUp(() => window = DedupWindow());

  test('same src|body in the same 5 s bucket dedups', () {
    expect(window.accept(msg(peerA, 'hello', inBucket)), isTrue);
    expect(
      window.accept(
        msg(peerA, 'hello', inBucket.add(const Duration(seconds: 2))),
      ),
      isFalse,
    );
  });

  test('same src|body in a later bucket is accepted (idempotence only)', () {
    expect(window.accept(msg(peerA, 'hello', inBucket)), isTrue);
    expect(
      window.accept(
        msg(peerA, 'hello', inBucket.add(const Duration(seconds: 10))),
      ),
      isTrue,
    );
  });

  test('different body is never a duplicate', () {
    expect(window.accept(msg(peerA, 'hello', inBucket)), isTrue);
    expect(window.accept(msg(peerA, 'hello!', inBucket)), isTrue);
  });

  test('different src is never a duplicate', () {
    expect(window.accept(msg(peerA, 'hello', inBucket)), isTrue);
    expect(window.accept(msg(peerB, 'hello', inBucket)), isTrue);
  });

  test('kind does not partition the key (src|body only, per plan §5.4)', () {
    expect(
      window.accept(msg(peerA, 'hello', inBucket, kind: InboundKind.dm)),
      isTrue,
    );
    expect(
      window.accept(msg(peerA, 'hello', inBucket, kind: InboundKind.broadcast)),
      isFalse,
    );
  });

  test('reset on reboot: same body in the same bucket must NOT dedup', () {
    expect(window.accept(msg(peerA, 'hello', inBucket)), isTrue);
    expect(window.accept(msg(peerA, 'hello', inBucket)), isFalse);
    window.reset(); // reboot: per-boot counters restart (plan §5.4)
    expect(window.accept(msg(peerA, 'hello', inBucket)), isTrue);
  });
}
