// The head unit's Bluetooth music (the firmware's com.qf.bluetooth app)
// over a fake channel: events in, commands out.
import 'dart:async';

import 'package:cart_dash/src/bluetooth/phone_bluetooth.dart';
import 'package:cart_dash/src/head_unit/units/qf/qf_media.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_source/media_source.dart';

import 'helpers.dart';

/// A fake `cartdash/qfbt` channel with a hand-moved clock.
class _Fake {
  _Fake() {
    source = QfMediaSource(
        events: events.stream,
        send: (c) async => sent.add(c),
        now: () => now,
        hold: const Duration(seconds: 2));
  }

  final events = StreamController<Object?>();
  final sent = <int>[];
  DateTime now = DateTime(2026, 10, 26, 9);
  late final QfMediaSource source;

  MediaState get s => source.state.value;

  Future<void> add(Map<String, Object?> e) async {
    events.add(e);
    await pumpEventQueue();
  }

  Future<void> props(
          {bool? connected = true,
          int? playState,
          int? positionMs,
          int? durationMs}) =>
      add({
        'type': 'props',
        'connected': connected,
        'address': '40:89:C2:4B:BD:2A',
        'playState': playState,
        'positionMs': positionMs,
        'durationMs': durationMs,
      });

  Future<void> info(String title, {String? artist, String? album}) =>
      add({'type': 'info', 'title': title, 'artist': artist, 'album': album});

  Future<void> dispose() async {
    source.dispose();
    await events.close();
  }
}

void main() {
  test('no vendor app: nothing playing, no phone, commands still harmless',
      () async {
    final f = _Fake();
    await f.add({'type': 'unavailable'});
    expect(f.s.track, isNull);
    expect(f.s.source, isNull);
    expect(f.s.playing, isFalse);
    f.source.togglePlay();
    expect(f.s.playing, isFalse, reason: 'no phone to play');
    await f.dispose();
  });

  test('connected phone, track info, real progress and play state', () async {
    final f = _Fake();
    await f.props(playState: 1, positionMs: 93689, durationMs: 250941);
    expect(
        f.s.source,
        const MediaPhone(
            id: '40:89:C2:4B:BD:2A', name: 'Phone', connected: true));
    expect(f.s.playing, isTrue);
    expect(f.s.track, isNull, reason: 'no name until the phone sends one');

    await f.info('Song A', artist: 'Band', album: 'LP');
    expect(f.s.track?.title, 'Song A');
    expect(f.s.track?.artist, 'Band');
    expect(f.s.track?.album, 'LP');
    expect(f.s.track?.duration, const Duration(milliseconds: 250941));
    expect(f.s.position, const Duration(milliseconds: 93689));
    expect(f.s.track?.artColors, artColorsFor('Song A', 'Band'));

    await f.props(playState: 2, positionMs: 94000, durationMs: 250941);
    expect(f.s.playing, isFalse, reason: 'the firmware says paused');
    await f.dispose();
  });

  test(
      'review 2026-12-14 (Codex probe) a track change and a stream with '
      'unknown length clear the old timing', () async {
    final f = _Fake();
    await f.info('Song A', artist: 'Band');
    await f.props(positionMs: 150000, durationMs: 180000);
    await f.info('Song A', artist: 'Band');
    expect(f.s.position, const Duration(seconds: 150));
    await f.info('Live radio', artist: 'Radio');
    expect(f.s.track!.duration, Duration.zero);
    expect(f.s.position, Duration.zero);
    await f.props(positionMs: 2000, durationMs: 9000);
    await f.props(positionMs: 3000, durationMs: 0);
    expect(f.s.track!.duration, Duration.zero);
    expect(f.s.position, Duration.zero);
    await f.dispose();
  });

  test('play/pause: a toggle command, optimistic, then the firmware wins',
      () async {
    final f = _Fake();
    await f.props(playState: 1, positionMs: 1000, durationMs: 200000);
    f.source.togglePlay();
    expect(f.sent, [QfCommand.play, QfCommand.toggle]);
    expect(f.s.playing, isFalse);

    // The property lags: a stale "playing" inside the hold is ignored.
    await f.props(playState: 1, positionMs: 2000, durationMs: 200000);
    expect(f.s.playing, isFalse);

    f.now = f.now.add(const Duration(seconds: 3));
    await f.props(playState: 1, positionMs: 3000, durationMs: 200000);
    expect(f.s.playing, isTrue, reason: 'after the hold the firmware wins');

    f.source.pause();
    f.source.play();
    f.source.next();
    f.source.previous();
    expect(f.sent, [
      QfCommand.play, // the phone was playing: claims the audio
      QfCommand.toggle,
      QfCommand.pause,
      QfCommand.play,
      QfCommand.next,
      QfCommand.previous,
    ]);
    expect(f.s.playing, isTrue);
    await f.dispose();
  });

  group('claiming the audio (the amp only switches to Bluetooth on focus)', () {
    test('a phone already playing on connect gets one play', () async {
      final f = _Fake();
      await f.props(playState: 1, positionMs: 1000, durationMs: 200000);
      expect(f.sent, [QfCommand.play]);
      // Still playing: nothing more.
      await f.props(playState: 1, positionMs: 2000, durationMs: 200000);
      await f.props(playState: 1, positionMs: 3000, durationMs: 200000);
      expect(f.sent, [QfCommand.play]);
      await f.dispose();
    });

    test('playing started from the phone after a pause gets one play',
        () async {
      final f = _Fake();
      await f.props(playState: 2, positionMs: 1000, durationMs: 200000);
      expect(f.sent, isEmpty, reason: 'paused: nothing to claim');
      f.now = f.now.add(const Duration(minutes: 1));
      await f.props(playState: 1, positionMs: 1000, durationMs: 200000);
      expect(f.sent, [QfCommand.play]);
      await f.dispose();
    });

    test('our own play already claims it: no second play', () async {
      final f = _Fake();
      await f.props(playState: 2, positionMs: 1000, durationMs: 200000);
      f.source.play();
      await f.props(playState: 1, positionMs: 1500, durationMs: 200000);
      expect(f.sent, [QfCommand.play]);
      await f.dispose();
    });

    test('a reconnect playing again claims it again', () async {
      final f = _Fake();
      await f.props(playState: 1, positionMs: 1000, durationMs: 200000);
      await f.props(connected: false);
      f.now = f.now.add(const Duration(minutes: 5));
      await f.props(playState: 1, positionMs: 1000, durationMs: 200000);
      expect(f.sent, [QfCommand.play, QfCommand.play]);
      await f.dispose();
    });
  });

  test('no readable properties: a new track counts as playing', () async {
    final f = _Fake();
    await f.props(connected: null);
    expect(f.s.source, isNull);
    await f.add({'type': 'link', 'state': 4, 'value': true});
    expect(f.s.source?.name, 'Phone');
    await f.info('Song B');
    expect(f.s.playing, isTrue);
    expect(f.s.track?.duration, Duration.zero);
    expect(f.s.track?.artist, '');
    f.source.togglePlay();
    expect(f.s.playing, isFalse);
    await f.dispose();
  });

  test('disconnect clears the track and the phone; empty info is ignored',
      () async {
    final f = _Fake();
    await f.props(playState: 1, positionMs: 1, durationMs: 1000);
    await f.info('Song C', artist: 'X');
    await f.info('  ');
    expect(f.s.track?.title, 'Song C');
    await f.add({'type': 'link', 'state': 5, 'value': false});
    expect(f.s.track, isNull);
    expect(f.s.source, isNull);
    expect(f.s.playing, isFalse);

    await f.props(playState: 1, positionMs: 1, durationMs: 1000);
    expect(f.s.source, isNotNull);
    await f.props(connected: false, playState: 1);
    expect(f.s.source, isNull);
    expect(f.s.playing, isFalse);
    await f.dispose();
  });

  test('the connected phone carries its real name from the module reader',
      () async {
    final events = StreamController<Object?>();
    final bt = ValueNotifier(const PhoneBtState());
    final m = QfMediaSource(events: events.stream, phoneName: bt);
    events.add({'type': 'props', 'connected': true, 'address': 'AA'});
    await pumpEventQueue();
    // Before the name is read: a plain "Phone".
    expect(m.state.value.phones.single.name, 'Phone');
    bt.value = const PhoneBtState(connected: true, phoneName: 'ipizzle');
    await pumpEventQueue();
    expect(m.state.value.phones.single.name, 'ipizzle');
    m.dispose();
    await events.close();
  });

  test(
      'review 2026-12-14 (Codex probe) a transport error or completion '
      'clears the connected phone and track', () async {
    final f = _Fake();
    await f.props(playState: 1);
    await f.info('Old Track');
    f.events.addError(StateError('transport failure'));
    await pumpEventQueue();
    expect(f.s.source, isNull);
    expect(f.s.track, isNull);
    expect(f.s.playing, isFalse);
    // An injected stream can recover without closing.
    await f.info('New Track');
    expect(f.s.track!.title, 'New Track');
    await f.events.close();
    expect(f.s.source, isNull);
    expect(f.s.track, isNull);
    f.source.dispose();
  });

  testWidgets(
      'review 2026-12-14 (Codex probe) the platform media channel '
      'reopens after failure and stops retrying on disposal', (tester) async {
    const channel = MethodChannel('cartdash/qfbt/events');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var starts = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'listen') starts++;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final m = QfMediaSource(send: (_) async {});
    await tester.pump();
    expect(starts, 1);
    await messenger.handlePlatformMessage(
        channel.name, channel.codec.encodeErrorEnvelope(code: 'lost'), (_) {});
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    expect(starts, 2);
    await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeSuccessEnvelope({'type': 'info', 'title': 'Back'}),
        (_) {});
    await tester.pump();
    expect(m.state.value.track!.title, 'Back');
    await messenger.handlePlatformMessage(channel.name, null, (_) {});
    await tester.pump();
    expect(m.state.value.track, isNull);
    m.dispose();
    await tester.pump(const Duration(seconds: 10));
    expect(starts, 2);
  });

  test('a channel error does not break the source', () async {
    final events = StreamController<Object?>();
    final m = QfMediaSource(
        events: events.stream,
        send: (_) async => throw StateError('no channel'));
    events.addError(StateError('no plugin'));
    await pumpEventQueue();
    m.next();
    await pumpEventQueue();
    expect(m.state.value.track, isNull);
    m.dispose();
    await events.close();
  });

  testWidgets('Media pane: playing before a track name, no fake progress',
      (tester) async {
    final f = _Fake();
    await tester.runAsync(() => f.props(playState: 1));
    final c = controllerFor(FakeBackend(values: parked()),
        app: 'builtin.media', media: f.source);
    await pumpDash(tester, c);
    expect(find.text('Bluetooth audio'), findsOneWidget);
    expect(find.text('From Phone'), findsOneWidget);
    final position = find.byKey(const Key('media.position'));
    expect(
        tester
            .widget<Visibility>(
                find.ancestor(of: position, matching: find.byType(Visibility)))
            .visible,
        isFalse);

    await tester.runAsync(() async {
      await f.info('Song D', artist: 'Band');
      await f.props(playState: 1, positionMs: 84000, durationMs: 200000);
    });
    await tester.pump();
    expect(find.text('Song D'), findsOneWidget);
    expect(find.text('1:24'), findsOneWidget);
    expect(
        tester
            .widget<Visibility>(
                find.ancestor(of: position, matching: find.byType(Visibility)))
            .visible,
        isTrue);

    await tester.tap(find.byKey(const Key('media.play')));
    await tester.pump();
    // The play on connect claimed the audio; then the button's toggle.
    expect(f.sent, [QfCommand.play, QfCommand.toggle]);
    expect(f.s.playing, isFalse);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
    await tester.runAsync(f.events.close);
  });
}
