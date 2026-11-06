// The rail volume on the head unit's real volume, Settings › Media and the
// album cover in the Media pane and Home tile.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/head_unit/units/qf/qf_media.dart';
import 'package:cart_dash/src/head_unit/units/qf/qf_volume.dart';
import 'package:cart_dash/src/media/album_art.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

/// A 1x1 PNG.
final _png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==');

class _Lookup implements ArtworkLookup {
  final asked = <String>[];
  @override
  Future<Uint8List?> find(ArtQuery q) async {
    asked.add('${q.artist} - ${q.title}');
    return _png;
  }
}

/// No disk in widget tests.
class _MemCache extends ArtDiskCache {
  _MemCache() : super(Directory('/nonexistent'));
  final _m = <String, Uint8List?>{};
  @override
  Future<({bool found, Uint8List? bytes})> read(String key) async =>
      (found: _m.containsKey(key), bytes: _m[key]);
  @override
  Future<void> write(String key, Uint8List? bytes) async => _m[key] = bytes;
}

Future<void> tap(WidgetTester tester, String key) async {
  await tester.tap(find.byKey(Key(key)));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

String text(WidgetTester tester, String key) =>
    tester.widget<Text>(find.byKey(Key(key))).data!;

const _live = SourceConfig(excar: SourceMode.live, charger: SourceMode.live);

void main() {
  group('rail volume on the head unit', () {
    late StreamController<Object?> bt, vol;
    late List<String> calls;
    late DateTime now;
    late QfMediaSource media;

    setUp(() {
      bt = StreamController<Object?>();
      vol = StreamController<Object?>();
      calls = [];
      now = DateTime(2026, 10, 27, 9);
      media = QfMediaSource(
          events: bt.stream,
          send: (_) async {},
          volume: QfVolume(
              events: vol.stream,
              call: (m, a) async => calls.add('$m ${a.values.single}'),
              now: () => now,
              throttle: Duration.zero));
    });

    Future<void> reading(WidgetTester tester, int v,
        {bool muted = false}) async {
      vol.add({'available': true, 'volume': v, 'max': 32, 'muted': muted});
      await tester.pump();
      await tester.pump();
    }

    testWidgets('shows the real level, follows the keys, sets and mutes',
        (tester) async {
      final c = await pumpDash(
          tester, controllerFor(FakeBackend(values: parked()), media: media));
      String shown() =>
          tester.widget<Text>(find.byKey(const Key('volume.value'))).data!;
      expect(shown(), '0', reason: 'not read yet');
      await reading(tester, 22);
      expect(shown(), '22');
      await reading(tester, 23); // the volume-up key
      expect(shown(), '23');

      final track = find.descendant(
          of: find.byKey(const Key('rail.volume')),
          matching: find.byType(GestureDetector));
      final r = tester.getRect(track);
      await tester.tapAt(Offset(r.center.dx, r.top + 2));
      await tester.pump();
      expect(shown(), '32');
      expect(calls, ['set 32']);

      await tap(tester, 'rail.mute');
      expect(calls, ['set 32', 'setMuted true']);
      expect(media.state.value.muted, isTrue);

      now = now.add(const Duration(seconds: 5));
      await reading(tester, 15, muted: false); // keys again
      expect(shown(), '15');
      c.dispose();
      unawaited(bt.close());
      unawaited(vol.close());
    });

    // Full screen, the Media pane has no rail (owner, 2026-11-06).
    testWidgets('the Media pane has its own volume and mute', (tester) async {
      final c = await pumpDash(
          tester, controllerFor(FakeBackend(values: parked()), media: media));
      c.open('builtin.media');
      await tester.pump();
      await reading(tester, 8);
      expect(text(tester, 'media.volume.value'), '8');
      expect(tester.widget<Slider>(find.byKey(const Key('media.volume'))).value,
          8);

      final r = tester.getRect(find.byKey(const Key('media.volume')));
      await tester.tapAt(Offset(r.right - 30, r.center.dy));
      await tester.pump();
      expect(calls.single, startsWith('set '));
      expect(int.parse(calls.single.split(' ').last), greaterThan(25));

      await tap(tester, 'media.mute');
      expect(calls.last, 'setMuted true');
      c.dispose();
      unawaited(bt.close());
      unawaited(vol.close());
    });
  });

  testWidgets('Settings › Media: album art lookup is off until switched on',
      (tester) async {
    final settings = DashSettings.memory();
    final c = await pumpDash(
        tester,
        controllerFor(FakeBackend(values: parked()),
            app: 'builtin.settings', settings: settings));
    expect(text(tester, 'settings.page.media.value'), 'Album art off');
    await tap(tester, 'settings.page.media');
    expect(find.textContaining('title and artist'), findsOneWidget);
    expect(
        tester
            .widget<Switch>(find.byKey(const Key('settings.albumArtOnline')))
            .value,
        isFalse);
    await tap(tester, 'settings.albumArtOnline');
    expect(settings.albumArtOnline, isTrue);
    c.dispose();
  });

  testWidgets('the cover shows in the Media pane and the Home tile when on',
      (tester) async {
    final settings = DashSettings.memory();
    final lookup = _Lookup();
    final art = AlbumArtService(
        lookup: lookup,
        cache: _MemCache(),
        enabled: () => settings.albumArtOnline,
        network: () async => true);
    final bt = StreamController<Object?>();
    final media = QfMediaSource(events: bt.stream, send: (_) async {});
    final c = await pumpDash(
        tester,
        controllerFor(FakeBackend(config: _live, values: parked()),
            settings: settings, media: media, albumArt: art));
    bt.add({'type': 'info', 'title': 'Cart Path Only', 'artist': 'Low Tide'});
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('media.art.cover')), findsNothing,
        reason: 'off by default');
    expect(lookup.asked, isEmpty);

    settings.albumArtOnline = true;
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(lookup.asked, ['Low Tide - Cart Path Only']);
    expect(find.byKey(const Key('media.art.cover')), findsOneWidget,
        reason: 'Home tile');

    c.open('builtin.media');
    await tester.pump();
    expect(find.byKey(const Key('media.art.cover')), findsOneWidget,
        reason: 'Media pane');
    expect(lookup.asked, hasLength(1), reason: 'cached');
    c.dispose();
    unawaited(bt.close());
  });
}
