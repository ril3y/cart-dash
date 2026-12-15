import 'dart:io';
import 'dart:typed_data';

import 'package:cart_dash/src/miniapps/loader.dart';
import 'package:flutter_test/flutter_test.dart';

/// The committed sample, used as a known-good folder.
final _sampleManifest =
    File('sample_miniapps/pack_peek/manifest.json').readAsStringSync();
final _sampleBlob = File('sample_miniapps/pack_peek/ui.rfw').readAsBytesSync();

Directory _folder(Directory root, String name) =>
    Directory('${root.path}/$name')..createSync(recursive: true);

void writeGood(Directory root, {String name = 'pack_peek'}) {
  final d = _folder(root, name);
  File('${d.path}/manifest.json').writeAsStringSync(_sampleManifest);
  File('${d.path}/ui.rfw').writeAsBytesSync(_sampleBlob);
}

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('miniapp_loader'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('loads a good folder into an AppEntry', () async {
    writeGood(tmp);
    final r = await const MiniAppLoader().scan([tmp]);
    expect(r.skipped, isEmpty);
    expect(r.loaded, hasLength(1));
    final app = r.loaded.single;
    expect(app.manifest.id, 'mini.pack_peek');
    expect(app.entry.id, 'mini.pack_peek');
    expect(app.entry.label, 'Pack Peek');
    expect(app.entry.locked, isFalse); // user-toggleable
    expect(app.entry.rail, isFalse);
    expect(r.entries, hasLength(1));
  });

  test('skips a folder with no manifest', () async {
    _folder(tmp, 'empty');
    final r = await const MiniAppLoader().scan([tmp]);
    expect(r.loaded, isEmpty);
    expect(r.skipped.single.reason, contains('no manifest.json'));
  });

  test('skips a folder with a malformed manifest', () async {
    final d = _folder(tmp, 'broken');
    File('${d.path}/manifest.json').writeAsStringSync('{ not json');
    final r = await const MiniAppLoader().scan([tmp]);
    expect(r.loaded, isEmpty);
    expect(r.skipped.single.reason, contains('not valid JSON'));
  });

  test('skips a folder whose .rfw entry is missing', () async {
    final d = _folder(tmp, 'noentry');
    File('${d.path}/manifest.json').writeAsStringSync(_sampleManifest);
    final r = await const MiniAppLoader().scan([tmp]);
    expect(r.loaded, isEmpty);
    expect(r.skipped.single.reason, contains('not found'));
  });

  test('skips a manifest needing a newer host', () async {
    final d = _folder(tmp, 'future');
    File('${d.path}/manifest.json').writeAsStringSync(_sampleManifest
        .replaceFirst('"minHostVersion": 1', '"minHostVersion": 99'));
    File('${d.path}/ui.rfw').writeAsBytesSync(_sampleBlob);
    final r = await const MiniAppLoader().scan([tmp]);
    expect(r.loaded, isEmpty);
    expect(r.skipped.single.reason, contains('needs host version 99'));
  });

  test('good and bad folders are independent (one bad does not sink the rest)',
      () async {
    writeGood(tmp, name: 'good');
    _folder(tmp, 'empty'); // no manifest
    final d = _folder(tmp, 'broken');
    File('${d.path}/manifest.json').writeAsStringSync('nope');
    final r = await const MiniAppLoader().scan([tmp]);
    expect(r.loaded, hasLength(1));
    expect(r.loaded.single.manifest.id, 'mini.pack_peek');
    expect(r.skipped, hasLength(2));
  });

  test('a later scan dir overrides an earlier one with the same id', () async {
    final a = Directory.systemTemp.createTempSync('miniapp_a');
    final b = Directory.systemTemp.createTempSync('miniapp_b');
    addTearDown(() => a.deleteSync(recursive: true));
    addTearDown(() => b.deleteSync(recursive: true));
    writeGood(a, name: 'pack_peek');
    writeGood(b, name: 'pack_peek_sd');
    final r = await const MiniAppLoader().scan([a, b]);
    // Same id in both -> one entry, plus a skip noting the override.
    expect(r.loaded, hasLength(1));
    expect(r.skipped.any((s) => s.reason.contains('overrides')), isTrue);
  });

  test('a non-existent scan dir is ignored', () async {
    final r = await const MiniAppLoader()
        .scan([Directory('${tmp.path}/does-not-exist')]);
    expect(r.loaded, isEmpty);
    expect(r.skipped, isEmpty);
  });

  group('installBundledMiniApps', () {
    Future<void> install(Directory into, String manifest, List<int> blob) =>
        installBundledMiniApps(
          into,
          (_) async => manifest,
          (_) async => ByteData.sublistView(Uint8List.fromList(blob)),
        );

    test('copies a missing sample, so the loader finds it', () async {
      await install(tmp, _sampleManifest, _sampleBlob);
      final r = await const MiniAppLoader().scan([tmp]);
      expect(r.loaded.single.manifest.id, 'mini.pack_peek');
    });

    test('same version is left alone; a new bundled version replaces it',
        () async {
      await install(tmp, _sampleManifest, [1, 2, 3]);
      final blob = File('${tmp.path}/pack_peek/ui.rfw');
      await install(tmp, _sampleManifest, [9, 9]); // same version: skipped
      expect(blob.readAsBytesSync(), [1, 2, 3]);

      final newer = _sampleManifest.replaceFirst(
          RegExp(r'"version": "[^"]*"'), '"version": "9.0.0"');
      await install(tmp, newer, [7]);
      expect(blob.readAsBytesSync(), [7]);
    });
  });
}
