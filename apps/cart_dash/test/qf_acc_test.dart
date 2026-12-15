import 'dart:async';

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/head_unit/units/qf/qf_acc.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a missing native seed reports unknown but a later edge recovers',
      () async {
    final feed = StreamController<Object?>.broadcast();
    final input = QfAccInput(events: feed.stream);
    final first = Completer<bool?>();
    final values = <bool?>[];
    final sub = input.changes.listen((value) {
      values.add(value);
      if (!first.isCompleted) first.complete(value);
    });
    try {
      expect(await first.future.timeout(const Duration(seconds: 5)), isNull);
      feed.add(true);
      await pumpEventQueue();
      expect(values, [null, true]);
    } finally {
      await sub.cancel();
      await feed.close();
    }
  });

  test(
    'the QF channel supplies one ACC receiver across backend replacement',
    () async {
      const channel = EventChannel('cartdash/qfacc/events');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      late MockStreamHandlerEventSink sink;
      var opens = 0, closes = 0;
      messenger.setMockStreamHandler(
        channel,
        MockStreamHandler.inline(
          onListen: (_, out) {
            opens++;
            sink = out;
          },
          onCancel: (_) {
            closes++;
          },
        ),
      );
      addTearDown(() => messenger.setMockStreamHandler(channel, null));
      final first = QfAccInput();
      final a = first.changes.listen((_) {});
      await pumpEventQueue();
      expect(opens, 1);
      sink.success(true);
      await pumpEventQueue();
      final replacement = QfAccInput();
      expect(replacement.current, isTrue);
      final seen = <bool?>[];
      final b = replacement.changes.listen(seen.add);
      await a.cancel();
      sink.success(false);
      await pumpEventQueue();
      expect(seen, [false]);
      expect(opens, 1);
      expect(closes, 0);
      await b.cancel();
      await pumpEventQueue();
      expect(closes, 1);
      expect(replacement.current, isNull);
    },
  );

  test(
    'shared ACC listeners cache observations only while connected',
    () async {
      var opens = 0, closes = 0;
      final feed = StreamController<Object?>.broadcast(
        onListen: () => opens++,
        onCancel: () => closes++,
      );
      final acc = QfAccInput(events: feed.stream);
      expect(acc.current, isNull);
      final events = <bool?>[], other = <bool?>[];
      final a = acc.changes.listen(events.add);
      final b = acc.changes.listen(other.add);
      expect(opens, 1);
      feed.add(true);
      await Future<void>.delayed(Duration.zero);
      expect(acc.current, isTrue);
      await a.cancel();
      expect(closes, 0);
      feed.add(false);
      await Future<void>.delayed(Duration.zero);
      expect(events, [true]);
      expect(other, [true, false]);
      await b.cancel();
      expect(closes, 1);
      expect(acc.current, isNull);
      final next = acc.changes.listen(events.add);
      expect(opens, 2);
      feed.add(null);
      feed.add(true);
      await Future<void>.delayed(Duration.zero);
      expect(events, [true, null, true]);
      expect(acc.source, 'hu.acc');
      expect(acc.quality, SignalQuality.live);
      await next.cancel();
      await feed.close();
    },
  );

  test(
      'an ACC channel error or bad value withdraws the observation until the next edge',
      () async {
    final feed = StreamController<Object?>.broadcast();
    final acc = QfAccInput(events: feed.stream);
    final values = <bool?>[];
    final sub = acc.changes.listen(values.add);
    feed.add(true);
    feed.addError(StateError('channel unavailable'));
    feed.add(false);
    feed.add('0');
    feed.add(true);
    await feed.close();
    await Future<void>.delayed(Duration.zero);
    expect(values, [true, null, false, null, true, null]);
    expect(acc.current, isNull);
    await sub.cancel();
  });
}
