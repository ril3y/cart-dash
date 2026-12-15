// docs/reference stays true to the code: generated blocks are current, the
// dart-define list matches what the code reads, the hand-written "filled
// by" table covers every namespace, and the docs name only paths that
// exist. Same idea as apps/cart_dash/test/core_integration_test.dart's
// asset-drift check: regenerate in memory, fail on any difference.
import 'dart:io';

import 'package:repo_docs/repo_docs.dart';
import 'package:test/test.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

void main() {
  final root = findRepoRoot();
  String read(String rel) => File('${root.path}/$rel').readAsStringSync();

  group('generated blocks', () {
    test('docs/reference is up to date (run dart run tool/gen_docs.dart)', () {
      final stale = regenerate(root).keys.toList();
      expect(stale, isEmpty,
          reason: 'stale: ${stale.join(', ')}. In packages/repo_docs run '
              '`dart run tool/gen_docs.dart`.');
    });

    test('every key, scope and package is in its table', () {
      final keys =
          generatedBody(read('docs/reference/bus-keys.md'), 'bus-keys')!;
      for (final s in Keys.specs) {
        expect(keys, contains('| `${s.key}` |'), reason: s.key);
      }
      final scopes = generatedBody(read('docs/reference/scopes.md'), 'scopes')!;
      for (final s in Scope.values) {
        expect(scopes, contains('| `${s.id}` |'), reason: s.id);
      }
      final pkgs =
          generatedBody(read('docs/reference/packages.md'), 'packages')!;
      final names = workspacePackages(root).map((p) => p.name).toList();
      expect(names, containsAll(['cart_core', 'vehicle_bus', 'cart_dash']));
      for (final n in names) {
        expect(pkgs, contains('| `$n` |'), reason: n);
      }
    });

    test('markers: a lost or unclosed block fails loudly', () {
      expect(() => replaceGenerated('no markers', 'x', 'y'),
          throwsFormatException);
      expect(() => replaceGenerated('<!-- generated: x -->', 'x', 'y'),
          throwsFormatException);
      expect(
          replaceGenerated(
              'a\n<!-- generated: x -->\nold\n<!-- /generated -->\nb',
              'x',
              'new'),
          'a\n<!-- generated: x -->\nnew\n<!-- /generated -->\nb');
    });

    test('the driver rule is read from import_boundary_test', () {
      final rule = readDriverRule(root);
      expect(rule.allowedImporters, {'cart_core', 'cart_ble', 'cart_mesh'});
      expect(rule.isDriver('excar_driver'), isTrue);
      expect(rule.isDriver('bm2_client'), isTrue);
      expect(rule.isDriver('vehicle_bus'), isFalse);
    });
  });

  group('dart-defines.md', () {
    test('lists exactly the defines the code reads', () {
      final code = definesInCode(root);
      final doc = definesInDoc(read('docs/reference/dart-defines.md'));
      expect(code.keys, isNotEmpty);
      final missing = code.keys.toSet().difference(doc);
      final extra = doc.difference(code.keys.toSet());
      expect(missing, isEmpty,
          reason: 'read by the code, not in the page: '
              '${[for (final k in missing) '$k (${code[k]!.join(', ')})']}');
      expect(extra, isEmpty,
          reason: 'in the page, no longer read by the code: $extra');
    });

    test('each row names a file that reads that define', () {
      final code = definesInCode(root);
      final page = read('docs/reference/dart-defines.md');
      final rows = RegExp(r'^\|\s*`([A-Z][A-Z0-9_]*)`.*\| `([^`]+)` \|$',
              multiLine: true)
          .allMatches(page)
          .toList();
      // Every documented define must parse as a full row: a malformed row
      // cannot slip past this test.
      expect({for (final m in rows) m.group(1)!}, definesInDoc(page));
      for (final m in rows) {
        expect(code[m.group(1)], contains(m.group(2)),
            reason: '${m.group(1)} is not read in ${m.group(2)}');
      }
    });
  });

  group('bus-keys.md "which code fills each namespace"', () {
    final constants =
        keyConstants(read('packages/vehicle_bus/lib/src/keys.dart'));

    test('every namespace has a row whose files write a key of it', () {
      final doc = read('docs/reference/bus-keys.md');
      final section = doc.substring(
          doc.indexOf('## Which code fills each namespace'),
          doc.indexOf('<!-- generated: bus-keys -->'));
      final seen = <String>{};
      for (final row in RegExp(r'^\| `(\w+)` \| (.*) \|$', multiLine: true)
          .allMatches(section)) {
        final ns = row.group(1)!;
        seen.add(ns);
        final files = [
          for (final m in RegExp(r'`([\w/]+\.dart)`').allMatches(row.group(2)!))
            'packages/cart_core/lib/src/${m.group(1)}'
        ];
        expect(files, isNotEmpty, reason: ns);
        for (final f in files) {
          final written = writtenKeys(read(f), constants);
          expect(written.any((k) => k.startsWith('$ns.')), isTrue,
              reason: '$f writes no $ns.* key (it writes $written)');
        }
      }
      expect(seen, {for (final n in Namespace.values) n.name});
    });

    test('writtenKeys: a write counts, a read does not', () {
      const src = """
class GpsSource {
  void start() {
    _put(Keys.gpsLat, bus.latest(Keys.bodyLights)?.value);
    final lights = bus.latest(Keys.bodyLights);
    _writer.put(Keys.relayLink, 'ready', at: now);
    other.compute(Keys.meshLink);
    _writer.put(Keys.relayLink, Keys.ctrlLink);
    // _writer.put(Keys.batterySocPct, 1);
    /// _put(Keys.gpsSpeedMph, 2);
  }

  void _put(String key, Object? value) =>
      _writer.put(key, value, quality: q, source: s, at: now());

  void _fix(bool on) => _setFix(Keys.gpsFix, on);

  void _setFix(String key, bool on) {
    _put(key, on);
  }

  void accessory(Accessory a) {
    _writer..put(Keys.accessory(a.id), true);
  }
}
""";
      expect(
          writtenKeys(src, constants),
          {
            'gps.lat',
            'relay.link',
            'gps.fix',
            'accessory.<id>',
          },
          reason: 'body.lights and mesh.link are only read; ctrl.link is '
              'a value, not the key; commented-out calls do not write');
    });
  });

  group('paths', () {
    test('docs name only repo paths that exist', () {
      final checked = checkedDocs(root).map((f) => f.path).toList();
      expect(checked, contains(endsWith('docs/reference/bus-keys.md')));
      expect(checked, contains(endsWith('docs/mini-apps.md')));
      expect(checked, isNot(contains(contains('/docs/specs/'))));
      final broken = brokenPaths(root);
      expect(broken, isEmpty, reason: broken.join('\n'));
    });

    test('a fixture: current docs are checked, records are not', () {
      final tmp = Directory.systemTemp.createTempSync('repo_docs');
      addTearDown(() => tmp.deleteSync(recursive: true));
      void file(String rel, String text) => File('${tmp.path}/$rel')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(text);
      file('packages/vehicle_bus/pubspec.yaml', 'name: vehicle_bus\n');
      file('packages/vehicle_bus/README.md', 'See `packages/gone/x.dart`.');
      file(
          'docs/architecture.md',
          'See `packages/vehicle_bus/pubspec.yaml` and `docs/nope.md`, '
              '[safety](safety.md), [web](https://example.com), [top](#a).');
      file('docs/safety.md', 'Back to [architecture](./architecture.md#x).');
      file('docs/glossary.md', '[missing](../packages/missing/README.md)');
      file('docs/guides/a.md', '`tools/missing.sh`');
      file('docs/specs/old.md', '`packages/never_built/lib/x.dart`');
      file('docs/research/n.md', '[gone](gone.md)');
      file('AGENTS.md', '`docs/architecture.md`');
      expect(brokenPaths(tmp)..sort(), [
        'docs/architecture.md: docs/nope.md',
        'docs/glossary.md: link ../packages/missing/README.md',
        'docs/guides/a.md: tools/missing.sh',
        'packages/vehicle_bus/README.md: packages/gone/x.dart',
      ]);
    });

    test('pathsIn and linksIn: what counts', () {
      expect(
          pathsIn('see `packages/a/b.dart:12`, `docs/x.md#top`, '
              '`apps/cart_dash` and `lib/x.dart`; not `packages/*` or '
              '`docs/<name>.md`.\n```\n`packages/in_fence`\n```'),
          ['packages/a/b.dart', 'docs/x.md', 'apps/cart_dash']);
      expect(
          linksIn('[a](../x.md#h) [b](https://w.org) [c](#top) '
              '[d](mailto:a@b) [e](sub/y%20z.md "title")\n'
              '```\n[f](in_fence.md)\n```'),
          ['../x.md', 'sub/y z.md']);
    });
  });
}
