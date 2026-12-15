import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/foundation.dart';

/// Where bundled theme files live in the app's assets.
const String kThemeAssetDir = 'assets/themes/';

/// At most this many dropped-in theme files are read (in name order).
const int kMaxDropInThemes = 16;

/// A dropped-in theme file larger than this is refused unread. A real one
/// is about 2 KB.
const int kMaxThemeFileBytes = 64 * 1024;

/// How long the drop-in scan may take before the dash starts without it.
const Duration kDropInBudget = Duration(seconds: 2);

/// At most this many entries (files of any kind, folders) are looked at in
/// the drop-in folder; a fuller folder is skipped whole.
const int kMaxDropInEntries = 256;

/// The name refusals of the drop-in folder as a whole are recorded under.
const String kDropInFolderName = 'themes folder';

/// Fills [registry] from theme files, without ever stopping the dash from
/// starting:
///
/// 1. the bundled ones: [assets] lists the app's assets (those under
///    [kThemeAssetDir] are read with [loadAsset]);
/// 2. then any dropped into the folder [dropIn] gives: a folder of at most
///    [kMaxDropInEntries] entries, its first [kMaxDropInThemes] `.json`
///    files in name order, each read up to [kMaxThemeFileBytes].
///
/// The drop-in scan is staged and committed only if it ends within
/// [budget]: a scan that is late changes nothing, even when it finishes
/// later. Each step fails on its own, and the built-in themes are always
/// there. A refused file is recorded with its reasons in
/// [ThemeRegistry.refused]. Never throws.
Future<void> loadThemeFiles(
  ThemeRegistry registry, {
  required Future<Iterable<String>> Function() assets,
  required Future<String> Function(String path) loadAsset,
  Future<Directory?> Function()? dropIn,
  Duration budget = kDropInBudget,
}) async {
  try {
    final bundled = (await assets())
        .where((a) => a.startsWith(kThemeAssetDir) && a.endsWith('.json'))
        .toList()
      ..sort();
    for (final a in bundled) {
      final name = a.substring(kThemeAssetDir.length);
      try {
        _commit(registry, name, (source: await loadAsset(a), refused: null));
      } on Object catch (e) {
        _commit(registry, name, (source: null, refused: 'cannot read: $e'));
      }
    }
  } on Object catch (e) {
    debugPrint('themes: bundled theme files skipped: $e');
  }
  if (dropIn == null) return;
  final scan = _DropInScan();
  try {
    final staged = await scan.run(dropIn).timeout(budget);
    for (final (name, file) in staged) {
      _commit(registry, name, file);
    }
  } on TimeoutException {
    // Whatever the scan finds from now on is thrown away.
    scan.cancelled = true;
    registry.refused[kDropInFolderName] = [
      'took longer than ${budget.inMilliseconds} ms; skipped'
    ];
    debugPrint('themes: dropped-in theme files took too long; skipped');
  } on Object catch (e) {
    scan.cancelled = true;
    registry.refused[kDropInFolderName] = ['cannot read: $e'];
    debugPrint('themes: dropped-in theme files skipped: $e');
  }
}

/// One file's outcome before it reaches the registry: its text, or why it
/// was refused unread.
typedef _Staged = ({String? source, String? refused});

void _commit(ThemeRegistry registry, String name, _Staged file) {
  if (file.refused case final why?) {
    registry.refused[name] = [why];
    debugPrint('themes: $name refused: $why');
    return;
  }
  if (!registry.addFile(name, file.source!)) {
    debugPrint('themes: $name refused: ${registry.refused[name]!.join('; ')}');
  }
}

class _DropInScan {
  bool cancelled = false;

  /// The folder's theme files, staged in name order. Touches no registry.
  Future<List<(String, _Staged)>> run(
      Future<Directory?> Function() dropIn) async {
    final dir = await dropIn();
    if (dir == null || cancelled || !await dir.exists()) return const [];
    final entries = <FileSystemEntity>[];
    await for (final e in dir.list()) {
      if (cancelled) return const [];
      entries.add(e);
      if (entries.length > kMaxDropInEntries) {
        return [
          (
            kDropInFolderName,
            (
              source: null,
              refused: 'more than $kMaxDropInEntries entries; '
                  'the folder is skipped'
            )
          )
        ];
      }
    }
    final files = entries
        .whereType<File>()
        .where((f) => f.path.endsWith('.json'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    final out = <(String, _Staged)>[];
    for (final (i, f) in files.indexed) {
      if (cancelled) return const [];
      final name = f.uri.pathSegments.last;
      if (i >= kMaxDropInThemes) {
        out.add((
          name,
          (
            source: null,
            refused: 'more than $kMaxDropInThemes theme files; only the '
                'first $kMaxDropInThemes are read'
          )
        ));
        continue;
      }
      try {
        final text = await readThemeFileBounded(f);
        out.add((
          name,
          text == null
              ? (
                  source: null,
                  refused: 'too big (more than $kMaxThemeFileBytes bytes)'
                )
              : (source: text, refused: null)
        ));
      } on Object catch (e) {
        out.add((name, (source: null, refused: 'cannot read: $e')));
      }
    }
    return out;
  }
}

/// [file]'s text, read through one handle and never more than
/// [maxBytes] + 1 bytes of it; null when it is longer than [maxBytes] (a
/// file growing while it is read included).
Future<String?> readThemeFileBounded(File file,
    {int maxBytes = kMaxThemeFileBytes}) async {
  final raf = await file.open();
  try {
    final bytes = await raf.read(maxBytes + 1);
    if (bytes.length > maxBytes) return null;
    return utf8.decode(bytes, allowMalformed: false);
  } finally {
    await raf.close();
  }
}
