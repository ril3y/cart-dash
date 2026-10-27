// QF firmware event parsing edges: Bluetooth link states, progress that
// overruns the track, blank text fields, and volume maps the firmware may
// send with odd values.
import 'dart:async';

import 'package:cart_dash/src/head_unit/units/qf/qf_media.dart';
import 'package:cart_dash/src/head_unit/units/qf/qf_volume.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_source/media_source.dart';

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

  Future<void> add(Object? e) async {
    events.add(e);
    await pumpEventQueue();
  }

  Future<void> dispose() async {
    source.dispose();
    await events.close();
  }
}

void main() {
  group('QfMediaSource', () {
    test('link state 4 connects; 3 and 5 disconnect and clear the track',
        () async {
      final f = _Fake();
      await f.add({'type': 'link', 'state': 4});
      expect(f.s.phones, hasLength(1));
      await f.add({'type': 'info', 'title': 'Song', 'artist': 'Band'});
      expect(f.s.track?.title, 'Song');
      for (final st in [3, 5]) {
        await f.add({'type': 'link', 'state': 4});
        await f.add({'type': 'info', 'title': 'Song'});
        await f.add({'type': 'link', 'state': st});
        expect(f.s.track, isNull, reason: 'state $st');
        expect(f.s.phones, isEmpty, reason: 'state $st');
        expect(f.s.playing, isFalse);
        expect(f.s.position, Duration.zero);
      }
      // Other link states (connecting, ...) change nothing.
      await f.add({'type': 'link', 'state': 4});
      await f.add({'type': 'link', 'state': 2});
      expect(f.s.phones, hasLength(1));
      await f.dispose();
    });

    test('position past the end is held at the end; no length, no progress',
        () async {
      final f = _Fake();
      await f.add({
        'type': 'props',
        'connected': true,
        'positionMs': 999999,
        'durationMs': 1000,
      });
      await f.add({'type': 'info', 'title': 'Short'});
      expect(f.s.position, const Duration(milliseconds: 1000));
      expect(f.s.track!.duration, const Duration(milliseconds: 1000));
      await f.add({
        'type': 'props',
        'connected': true,
        'positionMs': -50,
        'durationMs': 1000,
      });
      expect(f.s.position, Duration.zero);
      // A zero length (a stream) leaves the last progress alone.
      await f.add({
        'type': 'props',
        'connected': true,
        'positionMs': 500,
        'durationMs': 0,
      });
      expect(f.s.position, Duration.zero);
      await f.dispose();
    });

    test('progress and play state while disconnected are ignored', () async {
      final f = _Fake();
      await f.add({
        'type': 'props',
        'connected': null,
        'playState': 1,
        'positionMs': 10,
        'durationMs': 100,
      });
      expect(f.s.playing, isFalse);
      expect(f.s.position, Duration.zero);
      expect(f.s.phones, isEmpty);
      await f.dispose();
    });

    test('blank artist and album read as none; a blank title is ignored',
        () async {
      final f = _Fake();
      await f.add({'type': 'link', 'state': 4});
      await f.add(
          {'type': 'info', 'title': ' Song ', 'artist': '  ', 'album': ''});
      expect(f.s.track!.title, 'Song');
      expect(f.s.track!.artist, '');
      expect(f.s.track!.album, isNull);
      await f.add({'type': 'info', 'title': '   ', 'artist': 'Other'});
      expect(f.s.track!.title, 'Song');
      await f.dispose();
    });

    test('anything that is not a known event map is ignored', () async {
      final f = _Fake();
      final before = f.s;
      await f.add('text');
      await f.add(42);
      await f.add({'type': 'mystery'});
      await f.add({'no': 'type'});
      expect(identical(f.s, before), isTrue);
      await f.dispose();
    });

    test('next and previous go out whatever the state', () async {
      final f = _Fake();
      f.source.next();
      f.source.previous();
      await pumpEventQueue();
      expect(f.sent, [QfCommand.next, QfCommand.previous]);
      await f.dispose();
    });

    test('placeholder colours: stable per track, artist matters', () {
      expect(artColorsFor('A', 'B'), artColorsFor('A', 'B'));
      final all = {
        for (var i = 0; i < 40; i++) artColorsFor('Track $i', null),
      };
      expect(all.length, greaterThan(1));
    });
  });

  group('VolumeReading.fromEvent', () {
    test('defaults: max 32, settable, not muted', () {
      final r = VolumeReading.fromEvent({'available': true, 'volume': 7})!;
      expect(r.max, 32);
      expect(r.canSet, isTrue);
      expect(r.muted, isFalse);
      expect(r.toString(), 'VolumeReading(7/32)');
    });

    test('doubles are truncated, out of range clamped', () {
      expect(
          VolumeReading.fromEvent(
                  {'available': true, 'volume': 12.9, 'max': 15.0})!
              .volume,
          12);
      expect(
          VolumeReading.fromEvent({'available': true, 'volume': 99, 'max': 15})!
              .volume,
          15);
      expect(VolumeReading.fromEvent({'available': true, 'volume': -3})!.volume,
          0);
    });

    test('a zero or negative max, or no volume, is unreadable', () {
      expect(
          VolumeReading.fromEvent({'available': true, 'volume': 1, 'max': 0}),
          isNull);
      expect(VolumeReading.fromEvent({'available': true, 'max': 32}), isNull);
      expect(VolumeReading.fromEvent({'available': 'yes', 'volume': 3}), isNull,
          reason: 'only a real true counts');
    });

    test('read-only and muted show in toString; equality by value', () {
      final r = VolumeReading.fromEvent({
        'available': true,
        'volume': 0,
        'muted': true,
        'canSet': false,
      })!;
      expect(r.toString(), 'VolumeReading(0/32, muted, read-only)');
      expect(
          r,
          VolumeReading.fromEvent({
            'available': true,
            'volume': 0,
            'muted': true,
            'canSet': false,
          }));
      expect(r.hashCode, r.copyWith().hashCode);
      expect(r.copyWith(volume: 3), isNot(r));
    });
  });
}
