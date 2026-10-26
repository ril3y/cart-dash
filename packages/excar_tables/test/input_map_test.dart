import 'dart:convert';
import 'dart:io';

import 'package:excar_tables/excar_tables.dart';
import 'package:excar_tables/io.dart';
import 'package:test/test.dart';

const owner = ControllerIdentityFacts(
    table: 'TFW-P0301', fwId: 3, fwVer: 1, configId: 149, swId: 4, swVer: 201);

Map<String, Object?> minimal() => {
      'id': 'test-map',
      'name': 'Test',
      'match': {'table': 'TFW-P0301'},
      'inputs': {
        'park_brake': {'var': 'DISignal', 'bit': 14, 'verified': false},
      },
    };

void expectRejected(Map<String, Object?> j, String why) => expect(
    () => InputMap.fromJson(jsonDecode(jsonEncode(j))),
    throwsA(isA<FormatException>()
        .having((e) => e.message, 'message', contains(why))));

void main() {
  late ExcarTableStore store;
  late List<InputMap> maps;
  late VarTable p0301;
  setUpAll(() async {
    store = await packageTableStore();
    maps = await store.inputMaps();
    p0301 = await store.varTable('TFW-P0301');
  });

  group('decode', () {
    test('owner park brake: DISignal bit 14, active-low', () {
      final park = maps
          .firstWhere((m) => m.id == 'bintelli-beyond-tfw-p0301')
          .inputs['park_brake']!;
      expect(park.decode(0x4025), isFalse, reason: 'rest: released');
      expect(park.decode(0x402D), isFalse, reason: 'lever off, forward on');
      expect(park.decode(0x002D), isTrue, reason: 'lever on');
      expect(park.decode(0x0025), isTrue, reason: 'the dump (parked)');
      expect(park.describe(), 'DISignal bit 14 active-low');
    });

    test('equals, plain non-zero, bit 15 of a negative raw', () {
      const eq = InputSource(varName: 'HandBrakeState', equals: 1);
      expect(eq.decode(1), isTrue);
      expect(eq.decode(2), isFalse);
      expect(eq.decode(0), isFalse);
      const nz = InputSource(varName: 'FwdDI');
      expect(nz.decode(1), isTrue);
      expect(nz.decode(0), isFalse);
      const low = InputSource(varName: 'BrakeDI', activeLow: true);
      expect(low.decode(0), isTrue);
      expect(low.decode(1), isFalse);
      const b15 = InputSource(varName: 'X', bit: 15);
      expect(b15.decode(-32768), isTrue);
      expect(b15.decode(0x7FFF), isFalse);
    });
  });

  group('parser', () {
    test('the shipped maps parse and fit their tables', () async {
      expect(maps.map((m) => m.id), [
        'bintelli-beyond-tfw-p0301',
        'excar-vendor-default-tfw-p030x',
      ]);
      for (final m in maps) {
        for (final t in m.match.tables) {
          expect(m.problemsOn(await store.varTable(t)), isEmpty,
              reason: '${m.id} on $t');
        }
      }
      final owner = maps.first;
      expect(owner.inputs.containsKey('brake_pedal'), isTrue);
      expect(owner.inputs['brake_pedal'], isNull, reason: 'not sensed');
      expect(owner.verified, isTrue);
      expect(owner.match.specificity, 4);
      final vendor = maps.last;
      expect(vendor.verified, isFalse);
      expect(vendor.inputs['park_brake']!.equals, 1);
      expect(vendor.inputs['brake_pedal']!.varName, 'BrakeState');
    });

    test('every file in assets/input_maps is listed', () async {
      final dir = Directory('${await packageAssetsDir()}/input_maps');
      final files = [
        for (final f in dir.listSync())
          if (f.path.endsWith('.json')) f.uri.pathSegments.last
      ]..sort();
      expect(files, [...kInputMapFiles]..sort());
    });

    test('a minimal map', () {
      final m = InputMap.fromJson(minimal());
      expect(m.varNames, {'DISignal'});
      expect(m.verified, isFalse);
      expect(m.problemsOn(p0301), isEmpty);
    });

    test('rejects unknown fields, inputs and malformed sources', () {
      expectRejected({...minimal(), 'extra': 1}, 'unknown field "extra"');
      expectRejected({
        ...minimal(),
        'inputs': {'hand_brake': null}
      }, 'unknown input "hand_brake"');
      expectRejected({
        ...minimal(),
        'inputs': {
          'park_brake': {
            'var': 'DISignal',
            'bit': 14,
            'verified': false,
            'x': 1
          }
        }
      }, 'unknown field "x"');
      expectRejected({
        ...minimal(),
        'match': {'table': 'TFW-P0301', 'hwRev': 2}
      }, 'unknown match field "hwRev"');
      expectRejected({
        ...minimal(),
        'inputs': {
          'park_brake': {'var': 'DISignal', 'bit': 32, 'verified': false}
        }
      }, '"bit" must be an integer 0..31');
      expectRejected({
        ...minimal(),
        'inputs': {
          'park_brake': {
            'var': 'DISignal',
            'bit': 1,
            'equals': 1,
            'verified': false
          }
        }
      }, 'exclusive');
      expectRejected({
        ...minimal(),
        'inputs': {
          'park_brake': {
            'var': 'HandBrakeState',
            'equals': 1,
            'activeLow': true,
            'verified': false
          }
        }
      }, 'cannot go with "equals"');
      expectRejected({
        ...minimal(),
        'inputs': {
          'park_brake': {'var': 'DISignal', 'bit': 14}
        }
      }, '"verified" is required');
      expectRejected({
        ...minimal(),
        'inputs': {
          'park_brake': {'var': 'DISignal', 'verified': 'yesterday'}
        }
      }, 'YYYY-MM-DD');
      expectRejected({
        ...minimal(),
        'match': {'table': 'TFW-P0301', 'firmware': 3.1}
      }, 'firmware');
      expectRejected({...minimal(), 'inputs': {}}, 'non-empty');
      expectRejected({...minimal(), 'id': 'Bad Id'}, '"id"');
      expect(() => InputMap.parse('{'), throwsFormatException);
    });

    test('a variable the table lacks, or a bit beyond its width', () {
      final missing = InputMap.fromJson({
        ...minimal(),
        'inputs': {
          'park_brake': {'var': 'NoSuchVar', 'verified': false}
        }
      });
      expect(missing.problemsOn(p0301).single, contains('not in TFW-P0301'));
      final wide = InputMap.fromJson({
        ...minimal(),
        'inputs': {
          'park_brake': {'var': 'DISignal', 'bit': 16, 'verified': false}
        }
      });
      expect(wide.problemsOn(p0301).single, contains('beyond DISignal'));
    });
  });

  group('selection', () {
    test('the owner\'s controller gets the owner\'s map', () {
      final s = selectInputMap(maps, owner, p0301);
      expect(s.map!.id, 'bintelli-beyond-tfw-p0301');
      expect(s.choice, InputMapChoice.auto);
    });

    test('another configuration falls back to the vendor default', () {
      for (final id in [
        const ControllerIdentityFacts(
            table: 'TFW-P0301', fwId: 3, fwVer: 1, configId: 150, swId: 4),
        const ControllerIdentityFacts(
            table: 'TFW-P0301', fwId: 3, fwVer: 1, configId: 149, swId: 5),
        const ControllerIdentityFacts(table: 'TFW-P0301'),
      ]) {
        expect(selectInputMap(maps, id, p0301).map!.id,
            'excar-vendor-default-tfw-p030x');
      }
    });

    test('other tables: vendor default; unknown table: none', () async {
      final p0303 = await store.varTable('TFW-P0303');
      expect(
          selectInputMap(maps,
                  const ControllerIdentityFacts(table: 'TFW-P0303'), p0303)
              .map!
              .id,
          'excar-vendor-default-tfw-p030x');
      expect(
          selectInputMap(maps,
                  const ControllerIdentityFacts(table: 'TFW-P0999'), p0301)
              .map,
          isNull);
    });

    test('most specific wins; ties by id', () {
      InputMap m(String id, Map<String, Object?> match) => InputMap.fromJson({
            ...minimal(),
            'id': id,
            'match': match,
          });
      final list = [
        m('b-table', {'table': 'TFW-P0301'}),
        m('a-table', {'table': 'TFW-P0301'}),
        m('fw', {'table': 'TFW-P0301', 'firmware': '3.1'}),
        m('fw-sw', {'table': 'TFW-P0301', 'firmware': '3.1', 'swVer': 201}),
      ];
      expect(selectInputMap(list, owner, p0301).map!.id, 'fw-sw');
      expect(selectInputMap(list.take(2).toList(), owner, p0301).map!.id,
          'a-table');
    });

    test('manual override wins; a bad one falls back with a reason', () {
      final s = selectInputMap(maps, owner, p0301,
          overrideId: 'excar-vendor-default-tfw-p030x');
      expect(s.map!.id, 'excar-vendor-default-tfw-p030x');
      expect(s.choice, InputMapChoice.manual);
      final bad = selectInputMap(maps, owner, p0301, overrideId: 'nope');
      expect(bad.map!.id, 'bintelli-beyond-tfw-p0301');
      expect(bad.choice, InputMapChoice.auto);
      expect(bad.overrideProblem, contains('nope'));
    });
  });
}
