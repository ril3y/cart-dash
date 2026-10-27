// Album art: the opt-in iTunes lookup (fake HTTP), the disk cache and the
// service the Media pane reads.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cart_dash/src/media/album_art.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:media_source/media_source.dart';

/// Lets real file IO and the fake HTTP finish.
Future<void> _settle() => Future.delayed(const Duration(milliseconds: 100));

final _jpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4]);

const _track = MediaTrack(
    title: 'Cart Path Only',
    artist: 'Low Tide Static',
    album: 'Golden Hour',
    duration: Duration(minutes: 3));

Map<String, Object?> _result(String artist, String url,
        {String track = 'Cart Path Only', String album = 'Golden Hour'}) =>
    {
      'artistName': artist,
      'trackName': track,
      'collectionName': album,
      'artworkUrl100': url,
    };

/// iTunes: [results] for any search, [_jpeg] for any image.
MockClient _itunes(List<Map<String, Object?>> results, List<Uri> seen) =>
    MockClient((req) async {
      seen.add(req.url);
      if (req.url.path == '/search') {
        return http.Response(jsonEncode({'results': results}), 200);
      }
      return http.Response.bytes(_jpeg, 200);
    });

void main() {
  late Directory tmp;
  setUp(() async => tmp = await Directory.systemTemp.createTemp('art'));
  tearDown(() async => tmp.delete(recursive: true));

  group('ArtQuery', () {
    test('key folds case and spacing; empty title: no query', () {
      expect(const ArtQuery('Cart  Path Only', 'LOW tide static').key,
          const ArtQuery('cart path only', 'Low Tide Static').key);
      expect(const ArtQuery('A', 'B').key, isNot(const ArtQuery('B', 'A').key));
      expect(ArtQuery.of(null), isNull);
      expect(
          ArtQuery.of(const MediaTrack(
              title: '  ', artist: 'x', duration: Duration.zero)),
          isNull);
      expect(
          RegExp(r'^[0-9a-f]{16}$').hasMatch(ArtQuery.of(_track)!.key), isTrue);
    });
  });

  group('ITunesArtworkLookup', () {
    test('search sends only artist and title', () {
      final u = ITunesArtworkLookup.searchUri(ArtQuery.of(_track)!);
      expect(u.host, 'itunes.apple.com');
      expect(u.queryParameters['term'], 'Low Tide Static Cart Path Only');
      expect(u.queryParameters['entity'], 'song');
    });

    test('picks the same artist and asks for a large cover', () {
      final q = ArtQuery.of(_track)!;
      final url = ITunesArtworkLookup.pickArtwork(q, {
        'results': [
          _result('Someone Else', 'https://a.example/x/100x100bb.jpg'),
          _result('Low Tide Static',
              'https://is1.mzstatic.com/image/thumb/a/b/100x100bb.jpg'),
        ]
      });
      expect(url.toString(),
          'https://is1.mzstatic.com/image/thumb/a/b/600x600bb.jpg');
    });

    test('no result by that artist, no artwork, junk: null', () {
      final q = ArtQuery.of(_track)!;
      expect(
          ITunesArtworkLookup.pickArtwork(q, {
            'results': [_result('Someone Else', 'https://a/100x100bb.jpg')]
          }),
          isNull);
      expect(
          ITunesArtworkLookup.pickArtwork(q, {
            'results': [
              {'artistName': 'Low Tide Static'}
            ]
          }),
          isNull);
      expect(
          ITunesArtworkLookup.pickArtwork(q, {'results': <Object?>[]}), isNull);
      expect(ITunesArtworkLookup.pickArtwork(q, 'nope'), isNull);
    });

    test('find: search, then the cover bytes', () async {
      final seen = <Uri>[];
      final l = ITunesArtworkLookup(_itunes([
        _result('Low Tide Static', 'https://is1.mzstatic.com/a/100x100bb.jpg')
      ], seen));
      expect(await l.find(ArtQuery.of(_track)!), _jpeg);
      expect(seen.map((u) => u.path), ['/search', '/a/600x600bb.jpg']);
    });

    test('find: not an image, a server error', () async {
      final notImage = ITunesArtworkLookup(
          MockClient((req) async => req.url.path == '/search'
              ? http.Response(
                  jsonEncode({
                    'results': [
                      _result('Low Tide Static', 'https://x/100x100bb.jpg')
                    ]
                  }),
                  200)
              : http.Response('<html>', 200)));
      expect(await notImage.find(ArtQuery.of(_track)!), isNull);
      final down = ITunesArtworkLookup(
          MockClient((_) async => http.Response('busy', 503)));
      await expectLater(
          down.find(ArtQuery.of(_track)!), throwsA(isA<HttpException>()));
    });
  });

  group('ArtDiskCache', () {
    test('cover, miss with expiry', () async {
      var now = DateTime.now();
      final c = ArtDiskCache(tmp, now: () => now);
      expect((await c.read('k')).found, isFalse);
      await c.write('k', _jpeg);
      expect((await c.read('k')).bytes, _jpeg);
      await c.write('m', null);
      final miss = await c.read('m');
      expect(miss.found, isTrue);
      expect(miss.bytes, isNull);
      now = now.add(const Duration(days: 8));
      expect((await c.read('m')).found, isFalse, reason: 'retry old misses');
    });
  });

  group('AlbumArtService', () {
    AlbumArtService service(
            {required bool Function() enabled,
            required List<Uri> seen,
            bool network = true,
            List<Map<String, Object?>>? results}) =>
        AlbumArtService(
          lookup: ITunesArtworkLookup(_itunes(
              results ??
                  [
                    _result('Low Tide Static',
                        'https://is1.mzstatic.com/a/100x100bb.jpg')
                  ],
              seen)),
          cache: ArtDiskCache(tmp),
          enabled: enabled,
          network: () async => network,
        );

    test('off (the default): no lookups, no covers', () async {
      final seen = <Uri>[];
      final s = service(enabled: () => false, seen: seen);
      expect(s.artFor(_track), isNull);
      await _settle();
      expect(s.artFor(_track), isNull);
      expect(seen, isEmpty);
      s.dispose();
    });

    test('on: looks up once, notifies, then answers from memory and disk',
        () async {
      final seen = <Uri>[];
      final s = service(enabled: () => true, seen: seen);
      var notified = 0;
      s.addListener(() => notified++);
      expect(s.artFor(_track), isNull, reason: 'loading');
      expect(s.artFor(_track), isNull, reason: 'one lookup at a time');
      await _settle();
      expect(notified, 1);
      expect(s.artFor(_track), _jpeg);
      expect(seen, hasLength(2));
      s.dispose();

      // A new run: from disk, no network.
      final seen2 = <Uri>[];
      final s2 = service(enabled: () => true, seen: seen2, network: false);
      s2.artFor(_track);
      await _settle();
      expect(s2.artFor(_track), _jpeg);
      expect(seen2, isEmpty);
      s2.dispose();
    });

    test('metered or offline: no lookup', () async {
      final seen = <Uri>[];
      final s = service(enabled: () => true, seen: seen, network: false);
      s.artFor(_track);
      await _settle();
      expect(s.artFor(_track), isNull);
      expect(seen, isEmpty);
      s.dispose();
    });

    test('nothing found is remembered (no repeat lookups)', () async {
      final seen = <Uri>[];
      final s = service(enabled: () => true, seen: seen, results: []);
      s.artFor(_track);
      await _settle();
      expect(s.artFor(_track), isNull);
      await _settle();
      expect(seen, hasLength(1));
      s.dispose();
    });
  });
}
