// The mini-app examples in docs/reference/scopes.md, run through the real
// code: the accepted manifest through MiniAppManifest.parse, each rejected
// capability through it too, and the .rfwtxt example compiled and rendered
// in the dash (with a dotted key, `accessory.light.low_beam`, read through
// a quoted path component).
import 'dart:convert';
import 'dart:io';

import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/miniapps/loader.dart';
import 'package:cart_dash/src/miniapps/manifest.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rfw/formats.dart' show encodeLibraryBlob, parseLibraryFile;

import 'helpers.dart';

/// The fenced block in [doc] whose info string is `<lang> example:<name>`.
String example(String doc, String name) {
  final m = RegExp('^```\\w* example:$name\\n(.*?)^```',
          multiLine: true, dotAll: true)
      .firstMatch(doc);
  if (m == null) throw StateError('no example:$name block');
  return m.group(1)!;
}

/// MiniAppPane._bind (lib/src/miniapps/mini_app_pane.dart) puts `unit:
/// null` (and `value: null` for an absent key) into RFW's DynamicContent,
/// which rejects null: any key without a unit, such as every accessory.*
/// key, fails. Verified 2026-12-15: with those null fields left out, this
/// test passes unchanged. Set to false once the pane is fixed.
const _paneNullBug = false;

void main() {
  final doc = File('../../docs/reference/scopes.md').readAsStringSync();

  test('the documented manifest parses, with all three capability forms', () {
    final m = MiniAppManifest.parse(example(doc, 'manifest'));
    expect(m.capabilities, [
      'bus.read.battery',
      'bus.read.accessory.light.low_beam',
      'bus.read.drive.speed_mph',
    ]);
  });

  test('each documented rejected capability is rejected', () {
    final manifest =
        jsonDecode(example(doc, 'manifest')) as Map<String, Object?>;
    final rejected = example(doc, 'rejected')
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    expect(rejected, contains('vehicle.drive.read'),
        reason: 'a native scope name is not a manifest capability');
    for (final c in rejected) {
      final bad = jsonEncode({
        ...manifest,
        'capabilities': [c]
      });
      expect(
          () => MiniAppManifest.parse(bad), throwsA(isA<ManifestException>()),
          reason: c);
    }
  });

  test('the documented .rfwtxt compiles', () {
    final lib =
        parseLibraryFile(example(doc, 'rfwtxt'), sourceIdentifier: 'doc');
    expect(encodeLibraryBlob(lib), isNotEmpty);
  });

  testWidgets(
      'the documented .rfwtxt renders the dotted key '
      'data.bus.accessory."light.low_beam"',
      skip: _paneNullBug, (tester) async {
    final dir = Directory.systemTemp.createTempSync('scopes_example');
    addTearDown(() => dir.deleteSync(recursive: true));
    final app = Directory('${dir.path}/low_beam')..createSync();
    File('${app.path}/manifest.json')
        .writeAsStringSync(example(doc, 'manifest'));
    File('${app.path}/ui.rfw').writeAsBytesSync(encodeLibraryBlob(
        parseLibraryFile(example(doc, 'rfwtxt'), sourceIdentifier: 'doc')));
    final loaded =
        (await tester.runAsync(() => const MiniAppLoader().scan([dir])))!;
    expect(loaded.skipped, isEmpty, reason: '${loaded.skipped}');
    final registry = AppRegistry.memory([...builtInApps(), ...loaded.entries]);

    final c = controllerFor(
        FakeBackend(values: {...parked(), 'accessory.light.low_beam': true}),
        registry: registry,
        app: 'mini.low_beam');
    await pumpDash(tester, c);
    expect(find.text('Low beam is on'), findsOneWidget);
    expect(find.text('LOW BEAM'), findsOneWidget);
    expect(find.text('on'), findsWidgets);
    c.dispose();
  });
}
