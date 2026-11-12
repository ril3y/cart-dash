import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:vector_map_tiles/vector_map_tiles.dart';
import 'package:vector_tile_renderer/vector_tile_renderer.dart'
    show Theme, ThemeReader;

import 'offline_maps.dart';

/// The dash's font (cart_ui's Montserrat) for map labels.
const kMapFont = 'packages/cart_ui/Montserrat';

/// Source id of the offline tiles in [offlineMapStyle].
const kOfflineSource = 'protomaps';

/// Serves downloaded tiles to vector_map_tiles. A tile outside every
/// downloaded area is "not found", so that spot stays transparent and the
/// online raster map under it shows through.
class OfflineTileProvider extends VectorTileProvider {
  OfflineTileProvider(this.maps);
  final OfflineMaps maps;

  @override
  int get maximumZoom => OfflineMaps.maxZoom;
  @override
  int get minimumZoom => OfflineMaps.minZoom;
  @override
  TileOffset get tileOffset => TileOffset.DEFAULT;

  @override
  Future<Uint8List> provide(TileIdentity tile) async {
    final b = await maps.tile(tile.z, tile.x, tile.y);
    if (b == null) {
      throw ProviderException(
          message: 'not downloaded',
          statusCode: 404,
          retryable: Retryable.none);
    }
    return b;
  }
}

/// The downloaded areas drawn from vector tiles in the dash's colours.
class OfflineMapLayer extends StatelessWidget {
  const OfflineMapLayer({super.key, required this.maps, required this.night});
  final OfflineMaps maps;
  final bool night;

  @override
  Widget build(BuildContext context) => VectorTileLayer(
        key: ValueKey(night),
        tileProviders:
            TileProviders({kOfflineSource: OfflineTileProvider(maps)}),
        theme: offlineMapTheme(night: night),
        // Tiles are on disk already; no second file cache.
        fileCacheMaximumSizeInBytes: 0,
        maximumTileSubstitutionDifference: 3,
      );
}

final _themes = <bool, Theme>{};

Theme offlineMapTheme({required bool night}) =>
    _themes[night] ??= ThemeReader().read(offlineMapStyle(night: night));

/// A style for the Protomaps basemap schema (layers earth, landuse,
/// landcover, water, buildings, roads, places), plain and quiet like the
/// rest of the dash. No background layer: outside downloaded tiles the map
/// below shows.
Map<String, dynamic> offlineMapStyle({required bool night}) {
  final c = night
      ? const {
          'land': '#1d2125',
          'green': '#1f2a24',
          'water': '#22303b',
          'building': '#2a2f35',
          'casing': '#121518',
          'minor': '#3a4048',
          'major': '#4a525c',
          'highway': '#5a636e',
          'path': '#4a525c',
          'label': '#c3c9d1',
          'halo': '#16191c',
          'boundary': '#4a525c',
        }
      : const {
          'land': '#f2efe9',
          'green': '#dde8d4',
          'water': '#c9dfea',
          'building': '#e2ddd5',
          'casing': '#d2ccc2',
          'minor': '#ffffff',
          'major': '#ffffff',
          'highway': '#fbe7b5',
          'path': '#c9c2b6',
          'label': '#4c4f55',
          'halo': '#ffffff',
          'boundary': '#b9b2a6',
        };
  const greens = [
    'park',
    'forest',
    'wood',
    'nature_reserve',
    'golf_course',
    'grass',
    'grassland',
    'meadow',
    'playground',
    'cemetery',
    'garden',
    'pitch',
    'recreation_ground',
    'farmland',
    'orchard',
    'scrub',
    'heath',
  ];
  Map<String, dynamic> road(
          String id, List<String> kinds, String color, List<List<num>> width,
          {bool casing = false, List<num>? dash}) =>
      {
        'id': id,
        'type': 'line',
        'source': kOfflineSource,
        'source-layer': 'roads',
        'filter': ['in', 'kind', ...kinds],
        'layout': {'line-cap': 'round', 'line-join': 'round'},
        'paint': {
          'line-color': casing ? c['casing'] : color,
          'line-width': {'base': 1.4, 'stops': width},
          if (dash != null) 'line-dasharray': dash,
        },
      };
  List<List<num>> wider(List<List<num>> w, num by) => [
        for (final s in w) [s[0], s[1] + by]
      ];
  const minorW = [
    [12, 0.5],
    [14, 2],
    [16, 6],
    [18, 14]
  ];
  const majorW = [
    [8, 0.6],
    [12, 1.6],
    [14, 4],
    [16, 9],
    [18, 18]
  ];
  const highW = [
    [6, 0.8],
    [10, 1.6],
    [14, 5],
    [16, 11],
    [18, 22]
  ];
  return {
    'version': 8,
    'id': night ? 'cart-dash-night' : 'cart-dash-day',
    'name': night ? 'cart-dash-night' : 'cart-dash-day',
    'sources': {
      kOfflineSource: {'type': 'vector'},
    },
    'layers': [
      {
        'id': 'earth',
        'type': 'fill',
        'source': kOfflineSource,
        'source-layer': 'earth',
        'paint': {'fill-color': c['land']},
      },
      for (final l in ['landcover', 'landuse'])
        {
          'id': '$l-green',
          'type': 'fill',
          'source': kOfflineSource,
          'source-layer': l,
          'filter': ['in', 'kind', ...greens],
          'paint': {'fill-color': c['green']},
        },
      {
        'id': 'water',
        'type': 'fill',
        'source': kOfflineSource,
        'source-layer': 'water',
        'paint': {'fill-color': c['water']},
      },
      {
        'id': 'buildings',
        'type': 'fill',
        'source': kOfflineSource,
        'source-layer': 'buildings',
        'minzoom': 14,
        'paint': {'fill-color': c['building']},
      },
      {
        'id': 'boundaries',
        'type': 'line',
        'source': kOfflineSource,
        'source-layer': 'boundaries',
        'paint': {
          'line-color': c['boundary'],
          'line-width': 1,
          'line-dasharray': [3, 2],
        },
      },
      road(
          'path',
          ['path'],
          c['path']!,
          [
            [14, 0.6],
            [16, 1.4],
            [18, 3]
          ],
          dash: [2, 1.5]),
      road('minor-casing', ['minor_road', 'other'], '', wider(minorW, 1.5),
          casing: true),
      road('major-casing', ['major_road'], '', wider(majorW, 1.5),
          casing: true),
      road('highway-casing', ['highway'], '', wider(highW, 1.5), casing: true),
      road('minor', ['minor_road', 'other'], c['minor']!, minorW),
      road('major', ['major_road'], c['major']!, majorW),
      road('highway', ['highway'], c['highway']!, highW),
      {
        'id': 'road-labels',
        'type': 'symbol',
        'source': kOfflineSource,
        'source-layer': 'roads',
        'minzoom': 14,
        'filter': ['has', 'name'],
        'layout': {
          'symbol-placement': 'line',
          'text-field': '{name}',
          'text-font': [kMapFont],
          'text-size': {
            'stops': [
              [14, 10],
              [17, 13]
            ]
          },
        },
        'paint': {
          'text-color': c['label'],
          'text-halo-color': c['halo'],
          'text-halo-width': 1.5,
        },
      },
      {
        'id': 'place-labels',
        'type': 'symbol',
        'source': kOfflineSource,
        'source-layer': 'places',
        'filter': ['in', 'kind', 'locality', 'neighbourhood', 'macrohood'],
        'layout': {
          'text-field': '{name}',
          'text-font': [kMapFont],
          'text-size': {
            'stops': [
              [8, 11],
              [14, 15]
            ]
          },
        },
        'paint': {
          'text-color': c['label'],
          'text-halo-color': c['halo'],
          'text-halo-width': 2,
        },
      },
    ],
  };
}
