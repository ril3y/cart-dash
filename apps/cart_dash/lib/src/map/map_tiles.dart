import 'dart:ui' as ui;

import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';

import '../cart_profile.dart';

/// Android applicationId; flutter_map sends it in the tile User-Agent
/// (`flutter_map (com.ril3y.cartdash.cart_dash)`), as the OSM tile usage
/// policy asks.
const String kMapUserAgentPackage = 'com.ril3y.cartdash.cart_dash';

/// Where the Map app's tiles come from. The app uses [MapTiles.network];
/// tests and goldens use [MapTiles.grid], which never touches the network.
abstract class MapTiles {
  const MapTiles();

  /// Raster tiles from [MapConfig.tileUrl] with flutter_map's built-in
  /// on-disk cache in [cacheDirectory] (`main` passes app support, which
  /// the OS does not clear; without a directory there is no disk cache).
  ///
  /// Offline: a tile counts as fresh for [freshFor] whatever its HTTP
  /// headers say, so every area seen within that time draws with no
  /// internet. (A stale tile is only revalidated with the server; if that
  /// fails the tile stays blank, hence the long fresh age.) A failed tile is
  /// blank, never an error.
  const factory MapTiles.network(MapConfig config,
      {String? cacheDirectory,
      Duration freshFor,
      int maxCacheBytes}) = _NetworkTiles;

  /// A plain drawn grid (tests, goldens, demos without internet).
  const factory MapTiles.grid() = _GridTiles;

  String get urlTemplate;
  String get attribution;
  int get maxNativeZoom;

  /// Tiles fade in (off for goldens).
  bool get fadeIn;

  /// A new provider (each [TileLayer] owns and disposes its own).
  TileProvider provider();
}

class _NetworkTiles extends MapTiles {
  const _NetworkTiles(this.config,
      {this.cacheDirectory,
      this.freshFor = const Duration(days: 365),
      this.maxCacheBytes = 300 * 1000 * 1000});

  final MapConfig config;
  final String? cacheDirectory;
  final Duration freshFor;
  final int maxCacheBytes;

  @override
  String get urlTemplate => config.tileUrl;
  @override
  String get attribution => config.attribution;
  @override
  int get maxNativeZoom => config.maxNativeZoom;
  @override
  bool get fadeIn => true;

  @override
  TileProvider provider() => NetworkTileProvider(
        silenceExceptions: true,
        cachingProvider: cacheDirectory == null
            ? const DisabledMapCachingProvider()
            : BuiltInMapCachingProvider.getOrCreateInstance(
                cacheDirectory: cacheDirectory,
                maxCacheSize: maxCacheBytes,
                overrideFreshAge: freshFor,
              ),
      );
}

class _GridTiles extends MapTiles {
  const _GridTiles();

  @override
  String get urlTemplate => 'grid://{z}/{x}/{y}';
  @override
  String get attribution => 'Test grid';
  @override
  int get maxNativeZoom => 19;
  @override
  bool get fadeIn => false;

  @override
  TileProvider provider() => GridTileProvider();
}

/// Draws each tile locally: a light ground, a fine grid and a coarser
/// "street" grid. Synchronous, so goldens need no network and no waiting.
class GridTileProvider extends TileProvider {
  GridTileProvider();

  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) =>
      GridTileImage(coordinates.x, coordinates.y, coordinates.z);
}

@immutable
class GridTileImage extends ImageProvider<GridTileImage> {
  const GridTileImage(this.x, this.y, this.z);
  final int x, y, z;

  static const double size = 256;

  @override
  Future<GridTileImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
          GridTileImage key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(
          SynchronousFuture(ImageInfo(image: _draw())));

  ui.Image _draw() {
    final rec = ui.PictureRecorder();
    final c = Canvas(rec);
    c.drawRect(const Rect.fromLTWH(0, 0, size, size),
        Paint()..color = const Color(0xFFF2EFE9));
    final fine = Paint()
      ..color = const Color(0xFFDAD6CE)
      ..strokeWidth = 1;
    for (var i = 0.0; i < size; i += 32) {
      c.drawLine(Offset(i, 0), Offset(i, size), fine);
      c.drawLine(Offset(0, i), Offset(size, i), fine);
    }
    final street = Paint()
      ..color = const Color(0xFFFFFFFF)
      ..strokeWidth = 7;
    final edge = Paint()
      ..color = const Color(0xFFCFC9BE)
      ..strokeWidth = 9;
    for (final p in [edge, street]) {
      c.drawLine(const Offset(128, 0), const Offset(128, size), p);
      c.drawLine(const Offset(0, 128), const Offset(size, 128), p);
    }
    // A park block on some tiles, so the ground is not uniform.
    if ((x + 2 * y) % 3 == 0) {
      c.drawRRect(
          RRect.fromRectAndRadius(const Rect.fromLTWH(140, 140, 104, 104),
              const Radius.circular(6)),
          Paint()..color = const Color(0xFFCDE6C4));
    }
    return rec.endRecording().toImageSync(size.toInt(), size.toInt());
  }

  @override
  bool operator ==(Object other) =>
      other is GridTileImage && other.x == x && other.y == y && other.z == z;

  @override
  int get hashCode => Object.hash(x, y, z);
}

/// The Atlas look for map tiles: greyscale and pale in the day; inverted,
/// dark and low-contrast at night (same layout, dark palette).
ColorFilter mapTileFilter(CartPalette p) {
  // out = a * luminance + b, per channel.
  final (a, b) = p.isNight ? (-0.50, 150.0) : (0.55, 108.0);
  return ColorFilter.matrix([
    for (var i = 0; i < 3; i++) ...[a * .2126, a * .7152, a * .0722, 0, b],
    0,
    0,
    0,
    1,
    0,
  ]);
}
