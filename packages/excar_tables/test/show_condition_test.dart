import 'dart:convert';
import 'dart:io';

import 'package:excar_tables/excar_tables.dart';
import 'package:test/test.dart';

void main() {
  bool? ev(String s, Map<String, int> raw) => ShowCondition.parse(s).eval(raw);

  test('literals, comparisons, and/or/not, U16 prefix', () {
    expect(ev('(False)', {}), isFalse);
    expect(ev('(false)', {}), isFalse);
    expect(ev('(U16MotType = 1)', {'MotType': 1}), isTrue);
    expect(ev('(U16MotType =1)', {'MotType': 2}), isFalse);
    expect(ev('(U16ThroType <> 0)', {'ThroType': 3}), isTrue);
    expect(ev('(U16EncoderType == 3)', {'EncoderType': 3}), isTrue);
    expect(
        ev('(U16LowHighSpdSwitchMode > 19) or (U16LowHighSpdSwitchMode = 1)',
            {'LowHighSpdSwitchMode': 1}),
        isTrue);
    expect(
        ev(
            '((U16MotorControllerNo = 0) or (U16MotorControllerNo = 1)) and '
            '(U16ControlMode = 2)',
            {'MotorControllerNo': 1, 'ControlMode': 1}),
        isFalse);
    expect(ev('not (U16A = 1)', {'A': 2}), isTrue);
  });

  test('missing variables give null unless the answer is already known', () {
    expect(ev('(U16A = 1)', {}), isNull);
    expect(ev('(U16A = 1) and (False)', {}), isFalse);
    expect(ev('(U16A = 1) or (True)', {}), isTrue);
    expect(ShowCondition.parse('(U16A = 1) and (U16B <> 2)').variables,
        {'A', 'B'});
  });

  test('every condition in the bundled tables parses', () {
    for (final f in Directory('assets/tables').listSync().whereType<File>()) {
      final vars = (jsonDecode(f.readAsStringSync()) as Map)['vars'] as List;
      for (final v in vars.cast<Map<String, dynamic>>()) {
        final c = v['v'] as String?;
        if (c != null) {
          expect(() => ShowCondition.parse(c), returnsNormally,
              reason: '${f.path} ${v['n']}: $c');
        }
      }
    }
  });
}
