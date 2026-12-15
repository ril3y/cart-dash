import 'package:cart_dash/src/miniapps/manifest.dart';
import 'package:flutter_test/flutter_test.dart';

const _valid = '''
{
  "id": "mini.pack_peek",
  "name": "Pack Peek",
  "icon": "battery_5_bar",
  "version": "1.0.0",
  "minHostVersion": 1,
  "capabilities": ["bus.read.pack", "bus.read.drive.speed_mph"],
  "entry": "ui.rfw"
}
''';

void main() {
  group('MiniAppManifest.parse valid', () {
    test('parses every field', () {
      final m = MiniAppManifest.parse(_valid);
      expect(m.id, 'mini.pack_peek');
      expect(m.name, 'Pack Peek');
      expect(m.icon, 'battery_5_bar');
      expect(m.iconIsAsset, isFalse);
      expect(m.version, '1.0.0');
      expect(m.minHostVersion, 1);
      expect(m.capabilities, ['bus.read.pack', 'bus.read.drive.speed_mph']);
      expect(m.entry, 'ui.rfw');
    });

    test('empty capabilities list is allowed (static app)', () {
      final m = MiniAppManifest.parse(_valid.replaceFirst(
          '["bus.read.pack", "bus.read.drive.speed_mph"]', '[]'));
      expect(m.capabilities, isEmpty);
    });

    test('bus.read (all) is accepted', () {
      final m = MiniAppManifest.parse(_valid.replaceFirst(
          '"bus.read.pack", "bus.read.drive.speed_mph"', '"bus.read"'));
      expect(m.capabilities, ['bus.read']);
    });

    test('an asset-path icon is recognised', () {
      final m = MiniAppManifest.parse(
          _valid.replaceFirst('"battery_5_bar"', '"icon.webp"'));
      expect(m.iconIsAsset, isTrue);
    });
  });

  group('MiniAppManifest.parse rejects', () {
    void bad(String source, Pattern reason) {
      expect(
        () => MiniAppManifest.parse(source),
        throwsA(isA<ManifestException>()
            .having((e) => e.reason, 'reason', contains(reason))),
      );
    }

    test('not JSON', () => bad('{not json', 'not valid JSON'));
    test('not an object', () => bad('[]', 'must be a JSON object'));

    test('missing field', () {
      bad(_valid.replaceFirst(',\n  "entry": "ui.rfw"', ''),
          'missing field(s): entry');
    });

    test('unknown field', () {
      bad(
          _valid.replaceFirst(
              '"entry": "ui.rfw"', '"entry": "ui.rfw", "extra": 1'),
          'unknown field(s): extra');
    });

    test('bad id (no mini. prefix)', () {
      bad(_valid.replaceFirst('"mini.pack_peek"', '"builtin.pack"'),
          'must be "mini.<slug>"');
    });

    test('bad id (uppercase slug)', () {
      bad(_valid.replaceFirst('"mini.pack_peek"', '"mini.PackPeek"'),
          'must be "mini.<slug>"');
    });

    test('minHostVersion not an int', () {
      bad(_valid.replaceFirst('"minHostVersion": 1', '"minHostVersion": "1"'),
          'minHostVersion must be a positive integer');
    });

    test('capabilities not an array', () {
      bad(
          _valid.replaceFirst(
              '["bus.read.pack", "bus.read.drive.speed_mph"]', '"bus.read"'),
          'capabilities must be a JSON array');
    });

    test('unknown capability', () {
      bad(_valid.replaceFirst('"bus.read.pack"', '"bus.write.pack"'),
          'bad capability');
    });

    test('capability with unknown namespace', () {
      bad(_valid.replaceFirst('"bus.read.pack"', '"bus.read.rocket"'),
          'unknown bus namespace');
    });

    test('capability with unknown exact key', () {
      bad(_valid.replaceFirst('"bus.read.pack"', '"bus.read.pack.nonsense"'),
          'unknown bus key');
    });

    test('entry not .rfw', () {
      bad(_valid.replaceFirst('"ui.rfw"', '"ui.rfwtxt"'),
          'must be a .rfw file');
    });

    test('entry with a path escapes the folder', () {
      bad(_valid.replaceFirst('"ui.rfw"', '"../ui.rfw"'), 'bare filename');
    });

    test('empty name', () {
      bad(_valid.replaceFirst('"Pack Peek"', '""'), 'name must not be empty');
    });
  });
}
