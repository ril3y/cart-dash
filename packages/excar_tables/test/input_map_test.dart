import 'dart:convert';
import 'dart:io';

import 'package:excar_tables/excar_tables.dart';
import 'package:excar_tables/io.dart';
import 'package:test/test.dart';

const owner = ControllerIdentityFacts(
    table: 'TFW-P0301', fwId: 3, fwVer: 1, configId: 149, swId: 4, swVer: 201);

const vendorId = 'excar-vendor-default-tfw-p030x';

/// The owner's cart profile inputs, as the app builds them from
/// cart_profile.json (`controller` + `inputs`).
final Map<String, Object?> ownerCartJson = {
  'id': 'cart-profile',
  'name': 'White 6-seater (2023)',
  'source': 'cart profile',
  'match': {
    '_doc': 'comments are allowed',
    'table': 'TFW-P0301',
    'firmware': '3.1',
    'configId': 149,
    'swId': 4,
  },
  'inputs': {
    '_doc': 'comments are allowed',
    'park_brake': {
      'var': 'DISignal',
      'bit': 14,
      'activeLow': true,
      'verified': '2026-10-26',
      'source': 'docs/controller/input-mapping-2026-10-26.md',
    },
    'brake_pedal': null,
    'gear_forward': {'var': 'FwdDI', 'verified': '2026-10-26'},
    'gear_reverse': {'var': 'RevDI', 'verified': '2026-10-26'},
    'throttle_switch': {'var': 'ThrottleDI', 'verified': '2026-10-26'},
  },
};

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
  late List<InputMap> defaults;
  late VarTable p0301;
  late InputMap cart;
  setUpAll(() async {
    store = await packageTableStore();
    defaults = await store.inputMaps();
    p0301 = await store.varTable('TFW-P0301');
    cart = InputMap.fromJson(ownerCartJson);
  });

  group('decode', () {
    test('owner park brake: DISignal bit 14, active-low', () {
      final park = cart.inputs['park_brake']!;
      expect(park.decode(0x4025), isFalse, reason: 'rest: released');
      expect(park.decode(0x402D), isFalse, reason: 'lever off, forward on');
      expect(park.decode(0x002D), isTrue, reason: 'lever on');
      expect(park.decode(0x0025), isTrue, reason: 'the dump (parked)');
      expect(park.describe(), 'DISignal bit 14 active-low');
      expect(park.source, 'docs/controller/input-mapping-2026-10-26.md');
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
    test('only the vendor default ships here; it fits its tables', () async {
      expect(defaults.map((m) => m.id), [vendorId]);
      final vendor = defaults.single;
      for (final t in vendor.match.tables) {
        expect(vendor.problemsOn(await store.varTable(t)), isEmpty, reason: t);
      }
      expect(vendor.verified, isFalse);
      expect(vendor.inputs['park_brake']!.equals, 1);
      expect(vendor.inputs['park_brake']!.varName, 'HandBrakeState');
      expect(vendor.inputs['brake_pedal']!.varName, 'BrakeState');
    });

    test('the cart profile shape: comments, null = not sensed, verified', () {
      expect(cart.inputs.containsKey('brake_pedal'), isTrue);
      expect(cart.inputs['brake_pedal'], isNull);
      expect(cart.verified, isTrue);
      expect(cart.match.specificity, 4);
      expect(cart.problemsOn(p0301), isEmpty);
      expect(cart.varNames, {'DISignal', 'FwdDI', 'RevDI', 'ThrottleDI'});
    });

    test('every file in assets/input_maps is listed', () async {
      final dir = Directory('${await packageAssetsDir()}/input_maps');
      final files = [
        for (final f in dir.listSync())
          if (f.path.endsWith('.json')) f.uri.pathSegments.last
      ]..sort();
      expect(files, [...kInputMapFiles]..sort());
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
      expectRejected({
        ...minimal(),
        'inputs': {'_doc': 'only a comment'}
      }, 'non-empty');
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
    InputMapSelection select(ControllerIdentityFacts id,
            {InputMap? cartMap, VarTable? table}) =>
        selectInputMap(
            cart: cartMap,
            defaults: defaults,
            identity: id,
            table: table ?? p0301);

    test('the owner\'s controller gets the cart profile\'s inputs', () {
      final s = select(owner, cartMap: cart);
      expect(s.map, same(cart));
      expect(s.origin, InputMapOrigin.cartProfile);
      expect(s.mismatch, isNull);
    });

    test('another controller: vendor default, mismatch flagged', () {
      for (final id in [
        const ControllerIdentityFacts(
            table: 'TFW-P0301', fwId: 3, fwVer: 1, configId: 150, swId: 4),
        const ControllerIdentityFacts(
            table: 'TFW-P0301', fwId: 3, fwVer: 1, configId: 149, swId: 5),
        const ControllerIdentityFacts(table: 'TFW-P0301'),
      ]) {
        final s = select(id, cartMap: cart);
        expect(s.map!.id, vendorId);
        expect(s.origin, InputMapOrigin.vendorDefault);
        expect(s.mismatch, startsWith('The cart profile expects table '));
      }
    });

    test('no cart inputs: vendor default without a mismatch', () {
      final s = select(owner);
      expect(s.map!.id, vendorId);
      expect(s.mismatch, isNull);
    });

    test('cart inputs that do not fit the table: vendor default', () {
      final bad = InputMap.fromJson({
        ...ownerCartJson,
        'inputs': {
          'park_brake': {'var': 'NoSuchVar', 'verified': '2026-10-26'}
        }
      });
      final s = select(owner, cartMap: bad);
      expect(s.map!.id, vendorId);
      expect(s.mismatch, contains('NoSuchVar'));
    });

    test('other tables: vendor default; unknown table: none', () async {
      final p0303 = await store.varTable('TFW-P0303');
      expect(
          select(const ControllerIdentityFacts(table: 'TFW-P0303'),
                  table: p0303)
              .map!
              .id,
          vendorId);
      final none = select(const ControllerIdentityFacts(table: 'TFW-P0999'));
      expect(none.map, isNull);
      expect(none.origin, isNull);
    });

    test('most specific default wins; ties by id', () {
      InputMap m(String id, Map<String, Object?> match) =>
          InputMap.fromJson({...minimal(), 'id': id, 'match': match});
      final list = [
        m('b-table', {'table': 'TFW-P0301'}),
        m('a-table', {'table': 'TFW-P0301'}),
        m('fw', {'table': 'TFW-P0301', 'firmware': '3.1'}),
        m('fw-sw', {'table': 'TFW-P0301', 'firmware': '3.1', 'swVer': 201}),
      ];
      expect(
          selectInputMap(defaults: list, identity: owner, table: p0301).map!.id,
          'fw-sw');
      expect(
          selectInputMap(
                  defaults: list.take(2).toList(),
                  identity: owner,
                  table: p0301)
              .map!
              .id,
          'a-table');
    });
  });
}
