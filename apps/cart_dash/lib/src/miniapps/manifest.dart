import 'dart:convert';

import 'vehicle_read_api.dart';

/// The host mini-app API version. A manifest whose [MiniAppManifest.minHostVersion]
/// is greater than this is rejected by the loader (the app is too old for it).
/// Bump this when the widget catalog or capability grammar changes in a way
/// older hosts cannot satisfy.
const int kMiniAppHostVersion = 1;

/// A mini-app `manifest.json`, parsed and validated.
///
/// Schema (every field is required; unknown fields are rejected):
///
/// ```json
/// {
///   "id": "mini.pack_peek",
///   "name": "Pack Peek",
///   "icon": "battery_5_bar",
///   "version": "1.0.0",
///   "minHostVersion": 1,
///   "capabilities": ["bus.read.pack"],
///   "entry": "ui.rfw"
/// }
/// ```
///
///  * `id` — stable id, must start with `mini.` and be `mini.<slug>` where
///    slug is `[a-z0-9_]+`. Keeps mini-apps namespaced away from `builtin.*`.
///  * `name` — human label for the Apps grid.
///  * `icon` — a Material icon name from [kMiniAppIcons], or a bundled asset
///    path relative to the app folder (contains a `/` or ends with an image
///    extension).
///  * `version` — the mini-app's own version string (free-form, non-empty).
///  * `minHostVersion` — smallest host API version this app runs on.
///  * `capabilities` — read scopes (see [ReadScope]). May be empty (a purely
///    static app). NO write scope exists in the grammar.
///  * `entry` — the compiled `.rfw` UI blob filename in the app folder.
class MiniAppManifest {
  const MiniAppManifest({
    required this.id,
    required this.name,
    required this.icon,
    required this.version,
    required this.minHostVersion,
    required this.capabilities,
    required this.entry,
  });

  final String id;
  final String name;
  final String icon;
  final String version;
  final int minHostVersion;

  /// Declared read scopes, already validated (each parses via [ReadScope]).
  final List<String> capabilities;

  /// The `.rfw` blob filename, relative to the app folder.
  final String entry;

  /// True when [icon] names a bundled asset rather than a Material icon.
  bool get iconIsAsset =>
      icon.contains('/') ||
      const ['.png', '.webp', '.jpg', '.jpeg']
          .any((e) => icon.toLowerCase().endsWith(e));

  static const _required = {
    'id',
    'name',
    'icon',
    'version',
    'minHostVersion',
    'capabilities',
    'entry',
  };

  /// Parses [source] (the raw manifest.json text). Throws
  /// [ManifestException] with a clear reason on any problem.
  static MiniAppManifest parse(String source) {
    final Object? decoded;
    try {
      decoded = jsonDecode(source);
    } on FormatException catch (e) {
      throw ManifestException('not valid JSON: ${e.message}');
    }
    if (decoded is! Map) {
      throw const ManifestException('top level must be a JSON object');
    }
    final map = decoded.cast<String, Object?>();

    final unknown = map.keys.toSet().difference(_required);
    if (unknown.isNotEmpty) {
      throw ManifestException(
          'unknown field(s): ${(unknown.toList()..sort()).join(', ')}');
    }
    final missing = _required.difference(map.keys.toSet());
    if (missing.isNotEmpty) {
      throw ManifestException(
          'missing field(s): ${(missing.toList()..sort()).join(', ')}');
    }

    final id = _string(map, 'id');
    if (!_idPattern.hasMatch(id)) {
      throw ManifestException(
          'id "$id" must be "mini.<slug>" with slug [a-z0-9_]+');
    }
    final name = _string(map, 'name');
    if (name.trim().isEmpty) {
      throw const ManifestException('name must not be empty');
    }
    final icon = _string(map, 'icon');
    if (icon.trim().isEmpty) {
      throw const ManifestException('icon must not be empty');
    }
    final version = _string(map, 'version');
    if (version.trim().isEmpty) {
      throw const ManifestException('version must not be empty');
    }

    final minHostRaw = map['minHostVersion'];
    if (minHostRaw is! int || minHostRaw < 1) {
      throw const ManifestException(
          'minHostVersion must be a positive integer');
    }

    final capsRaw = map['capabilities'];
    if (capsRaw is! List) {
      throw const ManifestException('capabilities must be a JSON array');
    }
    final capabilities = <String>[];
    for (final c in capsRaw) {
      if (c is! String) {
        throw const ManifestException('capabilities must be strings');
      }
      try {
        ReadScope.parse(c); // validate; value discarded here.
      } on FormatException catch (e) {
        throw ManifestException('bad capability: ${e.message}');
      }
      capabilities.add(c);
    }

    final entry = _string(map, 'entry');
    if (!entry.endsWith('.rfw')) {
      throw ManifestException('entry "$entry" must be a .rfw file');
    }
    if (entry.contains('/') || entry.contains('\\') || entry.contains('..')) {
      throw ManifestException(
          'entry "$entry" must be a bare filename in the app folder');
    }

    return MiniAppManifest(
      id: id,
      name: name,
      icon: icon,
      version: version,
      minHostVersion: minHostRaw,
      capabilities: List.unmodifiable(capabilities),
      entry: entry,
    );
  }

  static final RegExp _idPattern = RegExp(r'^mini\.[a-z0-9_]+$');

  static String _string(Map<String, Object?> map, String key) {
    final v = map[key];
    if (v is! String) {
      throw ManifestException('"$key" must be a string');
    }
    return v;
  }
}

/// Thrown when a manifest is malformed. The [reason] is safe to log and to
/// show in a diagnostics list.
class ManifestException implements Exception {
  const ManifestException(this.reason);
  final String reason;
  @override
  String toString() => 'ManifestException: $reason';
}

/// Material icon names a manifest may use for its tile. Kept small and
/// explicit: mini-apps cannot reach arbitrary `IconData`, so the allowed set
/// is curated here and mapped to real icons by `miniAppIcon` in catalog.dart.
const Set<String> kMiniAppIconNames = {
  'extension',
  'widgets',
  'dashboard',
  'bolt',
  'battery_5_bar',
  'speed',
  'thermostat',
  'ev_station',
  'route',
  'insights',
  'tune',
  'map',
};
