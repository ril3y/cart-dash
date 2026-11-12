import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:media_source/media_source.dart';

/// Album art for the phone's music.
///
/// The head unit's Bluetooth module (an external SuDing RTL8761 behind the
/// gocsdk daemon) passes only title / artist / album from AVRCP: no cover
/// art, no image handle, no file (docs/head-units/k706.md, "Album art").
/// So artwork comes from an opt-in online lookup (Settings › Media › "Look
/// up album art online", off by default): the song's title and artist go
/// to the iTunes Search API (no key), the cover is cached on disk, and the
/// lookup only runs on an unmetered network with internet.

/// The words a lookup is keyed and searched by.
@immutable
class ArtQuery {
  const ArtQuery(this.title, this.artist, [this.album]);

  final String title;
  final String artist;
  final String? album;

  static ArtQuery? of(MediaTrack? t) {
    if (t == null) return null;
    final title = t.title.trim();
    if (title.isEmpty) return null;
    return ArtQuery(title, t.artist.trim(), t.album?.trim());
  }

  /// Stable file-name-safe key (title and artist, case and spacing folded).
  String get key {
    final s = '${_fold(artist)}\u0000${_fold(title)}';
    return '${_fnv(s, 0x811c9dc5)}${_fnv(s, 0x050c5d1f)}';
  }

  static String _fold(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();

  static String _fnv(String s, int seed) {
    var h = seed;
    for (final b in utf8.encode(s)) {
      h ^= b;
      h = (h * 0x01000193) & 0xffffffff;
    }
    return h.toRadixString(16).padLeft(8, '0');
  }

  @override
  bool operator ==(Object other) => other is ArtQuery && other.key == key;

  @override
  int get hashCode => key.hashCode;
}

/// Finds and downloads a cover for a song; null when there is none.
abstract class ArtworkLookup {
  Future<Uint8List?> find(ArtQuery q);
}

/// The iTunes Search API (public, keyless): one song search, the best
/// matching result's `artworkUrl100` asked for at [size] px, then that
/// image.
class ITunesArtworkLookup implements ArtworkLookup {
  ITunesArtworkLookup(this.client,
      {this.size = 600, this.timeout = const Duration(seconds: 8)});

  final http.Client client;
  final int size;
  final Duration timeout;

  static Uri searchUri(ArtQuery q) => Uri.https('itunes.apple.com', '/search', {
        'term': [q.artist, q.title].where((s) => s.isNotEmpty).join(' '),
        'media': 'music',
        'entity': 'song',
        'limit': '5',
      });

  /// The cover URL from a search response, preferring a result by the same
  /// artist (then the same album); null when nothing has artwork.
  static Uri? pickArtwork(ArtQuery q, Object? json, {int size = 600}) {
    if (json is! Map) return null;
    final results = json['results'];
    if (results is! List) return null;
    final items = [
      for (final r in results)
        if (r is Map && r['artworkUrl100'] is String) r
    ];
    if (items.isEmpty) return null;
    String norm(Object? s) => (s as String? ?? '').toLowerCase().trim();
    final artist = norm(q.artist);
    final album = norm(q.album);
    bool sameArtist(Map<Object?, Object?> r) {
      final a = norm(r['artistName']);
      return a.isNotEmpty && (a.contains(artist) || artist.contains(a));
    }

    // A cover by someone else is worse than none.
    final candidates = artist.isEmpty
        ? items
        : [
            for (final r in items)
              if (sameArtist(r)) r
          ];
    if (candidates.isEmpty) return null;
    int score(Map<Object?, Object?> r) =>
        (album.isNotEmpty && norm(r['collectionName']) == album ? 2 : 0) +
        (norm(r['trackName']) == norm(q.title) ? 1 : 0);
    var best = candidates.first;
    for (final r in candidates) {
      if (score(r) > score(best)) best = r;
    }
    final url = (best['artworkUrl100'] as String)
        .replaceFirst(RegExp(r'/\d+x\d+bb\.'), '/${size}x${size}bb.');
    return Uri.tryParse(url);
  }

  @override
  Future<Uint8List?> find(ArtQuery q) async {
    final res = await client.get(searchUri(q)).timeout(timeout);
    if (res.statusCode != 200) {
      throw HttpException('search ${res.statusCode}');
    }
    final art = pickArtwork(q, jsonDecode(res.body), size: size);
    if (art == null) return null;
    final img = await client.get(art).timeout(timeout);
    if (img.statusCode != 200) throw HttpException('art ${img.statusCode}');
    return looksLikeImage(img.bodyBytes) ? img.bodyBytes : null;
  }
}

/// JPEG or PNG magic bytes.
bool looksLikeImage(Uint8List b) =>
    (b.length > 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) ||
    (b.length > 8 &&
        b[0] == 0x89 &&
        b[1] == 0x50 &&
        b[2] == 0x4E &&
        b[3] == 0x47);

/// Covers on disk: `<key>.img` for a found cover, `<key>.none` for "looked,
/// nothing" (retried after [missTtl]).
class ArtDiskCache {
  ArtDiskCache(this.dir,
      {this.missTtl = const Duration(days: 7), DateTime Function()? now})
      : _now = now ?? DateTime.now;

  final Directory dir;
  final Duration missTtl;
  final DateTime Function() _now;

  File _img(String key) => File('${dir.path}/$key.img');
  File _none(String key) => File('${dir.path}/$key.none');

  /// The cached cover; `(found: false)` if not cached, `(found: true,
  /// bytes: null)` for a fresh miss.
  Future<({bool found, Uint8List? bytes})> read(String key) async {
    try {
      final img = _img(key);
      if (await img.exists()) {
        return (found: true, bytes: await img.readAsBytes());
      }
      final none = _none(key);
      if (await none.exists()) {
        final age = _now().difference(await none.lastModified());
        if (age < missTtl) return (found: true, bytes: null);
      }
    } on FileSystemException catch (e) {
      debugPrint('album art cache: $e');
    }
    return (found: false, bytes: null);
  }

  Future<void> write(String key, Uint8List? bytes) async {
    try {
      await dir.create(recursive: true);
      if (bytes == null) {
        await _none(key).writeAsString('');
      } else {
        await _img(key).writeAsBytes(bytes, flush: true);
        final none = _none(key);
        if (await none.exists()) await none.delete();
      }
    } on FileSystemException catch (e) {
      debugPrint('album art cache: $e');
    }
  }
}

/// Network fit for an optional lookup: online and not metered.
typedef NetworkCheck = Future<bool> Function();

/// Android: `cartdash/net` status (NetChannel.kt): online (validated) and
/// not metered. Any error means no.
Future<bool> unmeteredOnline() async {
  try {
    final m = await const MethodChannel('cartdash/net')
        .invokeMapMethod<String, Object?>('status');
    return m?['online'] == true && m?['metered'] != true;
  } on Object catch (e) {
    debugPrint('net: $e');
    return false;
  }
}

/// Album art for the UI: [artFor] answers from memory at once and loads
/// in the background (disk, then — only when [enabled] and [network] says
/// so — online), notifying when a cover arrives. Off means no lookups and
/// no covers shown; the disk cache is kept.
class AlbumArtService extends ChangeNotifier {
  AlbumArtService({
    required this.lookup,
    required this.cache,
    required bool Function() enabled,
    NetworkCheck? network,
    this.memory = 24,
    this.retryAfter = const Duration(minutes: 2),
    DateTime Function()? now,
  })  : _enabled = enabled,
        _network = network ?? unmeteredOnline,
        _now = now ?? DateTime.now;

  final ArtworkLookup lookup;
  final ArtDiskCache cache;
  final bool Function() _enabled;
  final NetworkCheck _network;
  final DateTime Function() _now;

  /// Covers kept in memory.
  final int memory;

  /// After a failed or skipped online try (offline, metered, an error),
  /// wait this long before trying the same song again.
  final Duration retryAfter;

  final _mem = <String, Uint8List?>{}; // insertion order = recency
  final _loading = <String>{};
  final _retryAt = <String, DateTime>{};
  bool _disposed = false;

  bool get enabled => _enabled();

  /// The cover for [track], or null (none, not loaded yet, or off).
  Uint8List? artFor(MediaTrack? track) {
    if (!enabled) return null;
    final q = ArtQuery.of(track);
    if (q == null) return null;
    final k = q.key;
    if (_mem.containsKey(k)) {
      final v = _mem.remove(k);
      _mem[k] = v; // most recent last
      return v;
    }
    final retry = _retryAt[k];
    if (!_loading.contains(k) && (retry == null || !_now().isBefore(retry))) {
      unawaited(_load(q));
    }
    return null;
  }

  Future<void> _load(ArtQuery q) async {
    final k = q.key;
    _loading.add(k);
    try {
      final disk = await cache.read(k);
      if (disk.found) {
        _remember(k, disk.bytes);
        return;
      }
      if (!enabled || !await _network()) {
        _retryAt[k] = _now().add(retryAfter);
        return;
      }
      final bytes = await lookup.find(q);
      await cache.write(k, bytes);
      _remember(k, bytes);
    } on Object catch (e) {
      debugPrint('album art: $e');
      _retryAt[k] = _now().add(retryAfter);
    } finally {
      _loading.remove(k);
    }
  }

  void _remember(String k, Uint8List? bytes) {
    if (_disposed) return;
    _retryAt.remove(k);
    _mem[k] = bytes;
    while (_mem.length > memory) {
      _mem.remove(_mem.keys.first);
    }
    if (bytes != null) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
