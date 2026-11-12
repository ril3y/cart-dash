import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:excar_tables/excar_tables.dart';
import 'package:excar_tables/io.dart';
import 'package:test/test.dart';

void main() {
  group('formula evaluator (vartable.py eval_expr port)', () {
    final scales = {
      'U16VoltageScale': 100,
      'U16CurrentScale': 10,
      'U16RpmScale': 1,
      'U16TorqueScale': 10,
      'U16MotorParaMaxTorque': 650,
      'U16UnitMaxCurrent': 3500,
      'U16BatNomVoltage': 4800,
      'U16PowerScale': 100,
      'U16FreqScale': 10,
      'U16UnitCurrentMaxRange': 7000,
      'U16MotorParaMaxSpeedRpm': 7200,
      'U16UnitVoltMaxRange': 10500,
    };
    final cases = <String, double>{
      '1.0': 1.0,
      '1': 1.0,
      '1/100': 0.01,
      '1/U16VoltageScale': 0.01,
      '1/U16CurrentScale': 0.1,
      'U16MotorParaMaxTorque/32767/U16TorqueScale': 650 / 32767 / 10,
      'U16UnitMaxCurrent/32767/U16CurrentScale': 3500 / 32767 / 10,
      'U16BatNomVoltage/10000/U16VoltageScale': 4800 / 10000 / 100,
      'U16PowerScale/1000': 0.1,
      '1/32767/U16FreqScale': 1 / 32767 / 10,
      'U16UnitCurrentMaxRange/(32767*U16CurrentScale)': 7000 / (32767 * 10),
      '-(U16MotorParaMaxSpeedRpm/U16RpmScale)': -7200,
      '-(U16UnitMaxCurrent/U16CurrentScale)': -350,
      'U16UnitVoltMaxRange/U16VoltageScale': 105,
      '2 - 3 * 4': -10,
      '(2 - 3) * 4': -4,
      '--5': 5,
      '1.5e2 / 3': 50,
      ' 7 ': 7,
    };
    cases.forEach((src, want) {
      test(
          src,
          () => expect(
              Formula.parse(src).evaluate(scales), closeTo(want, 1e-12)));
    });

    test('empty cells', () {
      expect(evalExpr(null, scales), isNull);
      expect(evalExpr('', scales), isNull);
      expect(evalExpr('-', scales), isNull);
      expect(evalScale(null, scales), 1.0);
      expect(evalExpr(42, scales), 42.0);
    });

    test('names are reported', () {
      expect(Formula.parse('U16A/(3*U16B)-U16A').names, {'U16A', 'U16B'});
    });

    test('missing scale variable', () {
      expect(() => Formula.parse('1/U16Nope').evaluate(scales),
          throwsA(isA<MissingScaleException>()));
    });

    test('division by zero is an error, not infinity', () {
      expect(() => Formula.parse('1/U16Z').evaluate({'U16Z': 0}),
          throwsA(isA<FormulaException>()));
    });

    for (final evil in [
      "__import__('os')",
      'os.system',
      'abs(1)',
      '2**8',
      '7 % 2',
      '1;2',
      '"x"',
      '1 2',
      '(1',
      '1)',
      '',
      '+1',
      'a[0]',
      '1 if 1 else 2',
      'lambda: 1',
      '1/U16VoltageScale & 1',
      '9foo',
    ]) {
      test('rejects ${jsonEncode(evil)}', () {
        expect(() => Formula.parse(evil), throwsA(isA<FormulaException>()));
      });
    }
  });

  group('generated assets', () {
    late ExcarTableStore store;
    setUpAll(() async => store = await packageTableStore());

    test(
        'all five tables load; scale/min/max formulas parse and only use SCALE vars',
        () async {
      for (final name in kShippedTables) {
        final t = await store.varTable(name);
        expect(t.vars.length, greaterThan(1000));
        final scaleNames = {
          for (final v in t.bySpecial('SCALE')) 'U16${v.name}'
        };
        expect(scaleNames, contains('U16VoltageScale'));
        for (final v in t.vars.values) {
          for (final cell in [v.scaleFormula, v.min, v.max]) {
            if (cell is! String || cell.trim().isEmpty || cell.trim() == '-') {
              continue;
            }
            final f = Formula.parse(cell);
            expect(scaleNames.containsAll(f.names), isTrue,
                reason: '$name ${v.name}: $cell');
          }
        }
        for (final p in [
          'FaultHistoryPointer',
          'AlarmHistoryPointer',
          'FaultStatusPointer',
          'AlarmStatusPointer',
          'FaultCountersPointer',
          'AlarmCountersPointer'
        ]) {
          expect(t[p].special, 'POINTER', reason: '$name $p');
        }
        final ft = await store.faultTable(name);
        expect(ft.byCode.length, greaterThanOrEqualTo(69));
      }
    });

    test('dash map names exist in every table with the same address', () async {
      final map = await store.dashMap();
      final p0301 = await store.varTable('TFW-P0301');
      for (final name in kShippedTables.skip(1)) {
        final t = await store.varTable(name);
        for (final v in map.values) {
          expect(t[v].addr, p0301[v].addr, reason: '$name $v');
        }
      }
    });

    test('manifest records sources and matches the files on disk', () async {
      final dir = await packageAssetsDir();
      final m = jsonDecode(File('$dir/manifest.json').readAsStringSync())
          as Map<String, dynamic>;
      final tables = m['tables'] as Map<String, dynamic>;
      expect(tables.keys, kShippedTables);
      for (final e in tables.entries) {
        for (final kind in ['parameters', 'faults']) {
          final k =
              (e.value as Map<String, dynamic>)[kind] as Map<String, dynamic>;
          expect(k['source'],
              startsWith('bintelli-excar/protocol/vartables_excarlive/'));
          expect(k['sourceSha256'], hasLength(64));
          final out = File('$dir/../${k['output']}').readAsStringSync();
          expect(sha256.convert(utf8.encode(out.trimRight())).toString(),
              k['outputSha256'],
              reason: '${e.key} $kind');
        }
      }
      // When the workbench is next to us, the recorded source hashes must
      // still match (detects a stale generation).
      final root = Directory('../../../bintelli-excar');
      if (root.existsSync()) {
        for (final e in tables.entries) {
          for (final kind in ['parameters', 'faults']) {
            final k =
                (e.value as Map<String, dynamic>)[kind] as Map<String, dynamic>;
            final src = File('${root.parent.path}/${k['source']}');
            expect(sha256.convert(src.readAsBytesSync()).toString(),
                k['sourceSha256']);
          }
        }
      }
    });

    test('fault tables: known rows and ICONLive fallback', () async {
      final ft = await store.faultTable('TFW-P0301');
      expect(ft.byCode[17]!.name, 'UnderVoltage');
      expect(ft.byCode[17]!.faultIndex, 19);
      expect(ft.byCode[68]!.alarmIndex, 41);
      expect(ft.byCode[23]!.name, 'UnderVoltageCutback');
      expect(ft.forBit(19, alarms: false)!.code, 17);
      expect(ft.forBit(41, alarms: true)!.code, 68);
      expect(ft.fallback, isNotEmpty);
      expect(ft.fallback.every((f) => f.fromFallback), isTrue);
    });
  });

  group('decode equals the Python full dump (TFW-P0301, all variables)', () {
    late VarTable t;
    late Map<String, dynamic> dump;
    setUpAll(() async {
      t = await (await packageTableStore()).varTable('TFW-P0301');
      dump = jsonDecode(
              File('test/fixtures/p0301-full-dump.json').readAsStringSync())
          as Map<String, dynamic>;
    });

    test('every variable: addr/type/size/decimals, scaled value, label, limits',
        () {
      final scales = {
        for (final e in (dump['scales'] as Map<String, dynamic>).entries)
          'U16${e.key}': e.value as num
      };
      final rows = (dump['rows'] as List).cast<List<Object?>>();
      expect(rows, hasLength(1651));
      var checked = 0;
      for (final r in rows) {
        final v = t[r[0] as String];
        expect(v.addr, r[6]);
        expect(v.type, r[7]);
        expect(v.size, r[8]);
        expect(v.decimals, r[9], reason: v.name);
        expect(v.unit, r[10], reason: v.name);
        final raw = r[1] as int;
        final got = v.scaled(raw, scales);
        final want = r[2] as num;
        expect(got, want, reason: '${v.name} raw $raw');
        expect(got is int, want is int, reason: '${v.name} int-ness');
        expect(v.labelFor(raw), r[3], reason: v.name);
        final (lo, hi) = v.limits(scales);
        expect(
            lo, r[4] == null ? isNull : closeTo((r[4] as num).toDouble(), 1e-9),
            reason: '${v.name} min');
        expect(
            hi, r[5] == null ? isNull : closeTo((r[5] as num).toDouble(), 1e-9),
            reason: '${v.name} max');
        checked++;
      }
      expect(checked, 1651);
    });

    test('DirtyFlag0 reads 0xA5A5 and the bytes round-trip through unpack', () {
      final rows = (dump['rows'] as List).cast<List<Object?>>();
      final r = rows.firstWhere((r) => r[0] == 'DirtyFlag0');
      expect((r[1] as int) & 0xFFFF, 0xA5A5);
      final v = t['DirtyFlag0'];
      expect(v.unpack(Uint8List.fromList([0xA5, 0xA5])), r[1]);
      expect(t['OperatingTime'].unpack(Uint8List.fromList([1, 0, 0, 0x80])),
          0x80000001);
      expect(t['DCCurrent'].unpack(Uint8List.fromList([0xFF, 0xFF])), -1);
    });
  });

  test('tableName', () {
    expect(tableName(3, 1), 'TFW-P0301');
    expect(tableName(12, 4), 'TFW-P1204');
  });

  test('Python-compatible rounding', () {
    expect(roundHalfEven(0.5), 0);
    expect(roundHalfEven(1.5), 2);
    expect(roundHalfEven(-2.5), -2);
    expect(roundTo(5049 * (1 / 100), 2), 50.49);
    expect(roundTo(50.505, 2), anyOf(50.5, 50.51));
  });
}
