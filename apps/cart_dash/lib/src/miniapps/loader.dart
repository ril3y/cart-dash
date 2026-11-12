import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../registry.dart';
import 'catalog.dart';
import 'manifest.dart';
import 'mini_app_pane.dart';
import 'vehicle_read_api.dart';

/// One mini-app that loaded cleanly.
class LoadedMiniApp {
  const LoadedMiniApp(this.manifest, this.folder, this.entry);
  final MiniAppManifest manifest;

  /// The mini-app's folder on disk.
  final String folder;

  /// The AppEntry placed into the registry.
  final AppEntry entry;
}

/// One folder the loader refused, with a human reason (logged and surfaced
/// for diagnostics).
class SkippedMiniApp {
  const SkippedMiniApp(this.path, this.reason);
  final String path;
  final String reason;
  @override
  String toString() => '$path: $reason';
}

/// The outcome of a scan.
class MiniAppLoadResult {
  const MiniAppLoadResult(this.loaded, this.skipped);
  final List<LoadedMiniApp> loaded;
  final List<SkippedMiniApp> skipped;

  List<AppEntry> get entries => [for (final a in loaded) a.entry];
}

/// Scans [scanDirs] for mini-app folders (each folder = `manifest.json` + its
/// `.rfw` + optional assets), validates each, and returns [AppEntry]s whose
/// `pane` renders the `.rfw` via [MiniAppPane].
///
/// Bad folders are skipped with a logged reason, never crashing the scan.
/// Later scan dirs win on an id clash (so `/sdcard/CartDash/apps` can override
/// a bundled copy); a duplicate id is skipped with a reason. Earlier errors in
/// one folder never affect the others.
class MiniAppLoader {
  const MiniAppLoader();

  Future<MiniAppLoadResult> scan(List<Directory> scanDirs) async {
    final loaded = <String, LoadedMiniApp>{};
    final skipped = <SkippedMiniApp>[];

    for (final dir in scanDirs) {
      if (!dir.existsSync()) continue;
      final List<FileSystemEntity> children;
      try {
        children = dir.listSync();
      } on Object catch (e) {
        skipped.add(SkippedMiniApp(dir.path, 'cannot list directory: $e'));
        continue;
      }
      for (final child in children) {
        if (child is! Directory) continue;
        final result = await _loadFolder(child);
        switch (result) {
          case _Ok(:final app):
            if (loaded.containsKey(app.manifest.id)) {
              // Later scan dir overrides an earlier one with the same id.
              skipped.add(SkippedMiniApp(
                  child.path, 'overrides earlier ${app.manifest.id}'));
            }
            loaded[app.manifest.id] = app;
          case _Bad(:final reason):
            skipped.add(SkippedMiniApp(child.path, reason));
        }
      }
    }

    for (final s in skipped) {
      debugPrint('miniapp: skipped $s');
    }
    return MiniAppLoadResult(loaded.values.toList(), skipped);
  }

  Future<_LoadOutcome> _loadFolder(Directory folder) async {
    final manifestFile = File('${folder.path}/manifest.json');
    if (!manifestFile.existsSync()) {
      return const _Bad('no manifest.json');
    }
    final MiniAppManifest manifest;
    try {
      manifest = MiniAppManifest.parse(await manifestFile.readAsString());
    } on ManifestException catch (e) {
      return _Bad(e.reason);
    } on Object catch (e) {
      return _Bad('cannot read manifest.json: $e');
    }

    if (manifest.minHostVersion > kMiniAppHostVersion) {
      return _Bad('needs host version ${manifest.minHostVersion}, '
          'this host is $kMiniAppHostVersion');
    }

    final entryFile = File('${folder.path}/${manifest.entry}');
    if (!entryFile.existsSync()) {
      return _Bad('entry "${manifest.entry}" not found');
    }
    final Uint8List blob;
    try {
      blob = await entryFile.readAsBytes();
    } on Object catch (e) {
      return _Bad('cannot read ${manifest.entry}: $e');
    }

    final scopes = [for (final c in manifest.capabilities) ReadScope.parse(c)];
    final icon = manifest.iconIsAsset
        ? Icons.extension_rounded
        : miniAppIcon(manifest.icon);
    final folderPath = folder.path;

    final entry = AppEntry(
      id: manifest.id,
      label: manifest.name,
      icon: icon,
      // Mini-apps are user-toggleable (not locked) and not on the rail.
      pane: (_) => MiniAppPane(
        manifest: manifest,
        blob: blob,
        folder: folderPath,
        scopes: scopes,
      ),
    );
    return _Ok(LoadedMiniApp(manifest, folderPath, entry));
  }
}

sealed class _LoadOutcome {
  const _LoadOutcome();
}

class _Ok extends _LoadOutcome {
  const _Ok(this.app);
  final LoadedMiniApp app;
}

class _Bad extends _LoadOutcome {
  const _Bad(this.reason);
  final String reason;
}

/// Copies bundled sample mini-apps into [into] so the loader (which scans the
/// filesystem) finds them. A sample is (re)copied when its folder is missing
/// or the installed manifest's `version` differs from the bundled one, so an
/// app update ships a newer sample; an unchanged version is left alone. (To
/// hide a sample, the owner turns it off in Apps > Edit.)
///
/// [loadString]/[loadBytes] read from the app's asset bundle; each sample's
/// assets live under `sample_miniapps/<id>/`. Only `manifest.json` and the
/// manifest's declared `entry` blob are copied (enough for slice 1's sample).
Future<void> installBundledMiniApps(
  Directory into,
  Future<String> Function(String asset) loadString,
  Future<ByteData> Function(String asset) loadBytes, {
  List<String> ids = const ['pack_peek'],
}) async {
  for (final id in ids) {
    try {
      final manifestText =
          await loadString('sample_miniapps/$id/manifest.json');
      final manifest = MiniAppManifest.parse(manifestText);
      final dest = Directory('${into.path}/$id');
      final installed = File('${dest.path}/manifest.json');
      if (installed.existsSync()) {
        try {
          final current = MiniAppManifest.parse(installed.readAsStringSync());
          if (current.version == manifest.version) continue;
        } on Object {
          // Unreadable install: overwrite it with the bundled copy.
        }
      }
      dest.createSync(recursive: true);
      final blob = await loadBytes('sample_miniapps/$id/${manifest.entry}');
      File('${dest.path}/${manifest.entry}')
          .writeAsBytesSync(blob.buffer.asUint8List());
      // Manifest last: a half-copied folder never looks like a valid install.
      installed.writeAsStringSync(manifestText);
    } on Object catch (e) {
      debugPrint('miniapp: could not install bundled sample "$id": $e');
    }
  }
}
