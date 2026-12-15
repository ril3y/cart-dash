import 'package:cart_core/cart_core.dart';
import 'package:cart_core/src/battery_health.dart';
import 'package:lester_protocol/lester_protocol.dart' show HistoryRecord;
import 'package:test/test.dart';

void main() {
  final now = DateTime(2026, 12, 15, 12);

  test('unknown chemistry: no grade, no maintenance advice, asks for it', () {
    final v = evaluateBatteryHealth(
        history: const <HistoryRecord>[],
        now: now,
        source: 'test',
        totalCharges: 12,
        pack: const PackModel(chemistry: PackChemistry.unknown));
    expect(v.grade, isNull);
    expect(v.gradeLabel, 'Pack chemistry not set');
    expect(v.findings, isEmpty);
    expect(v.needs, ['The pack chemistry (Settings › Cart setup)']);
    expect(v.wateringOverdue, isFalse);
    expect(v.wateringLine, contains('no watering advice'));
    expect(v.equalizeLine, contains('no equalize advice'));
    expect(v.totalCharges, 12);
  });

  test('flooded still gets watering advice; sealed packs say so', () {
    final flooded = evaluateBatteryHealth(
        history: const <HistoryRecord>[],
        now: now,
        source: 'test',
        totalCharges: 0);
    expect(flooded.wateringLine, isNot(contains('Sealed')));
    expect(flooded.gradeLabel, isNot('Pack chemistry not set'));
    final agm = evaluateBatteryHealth(
        history: const <HistoryRecord>[],
        now: now,
        source: 'test',
        totalCharges: 0,
        pack: const PackModel(chemistry: PackChemistry.agm));
    expect(agm.wateringLine, 'Sealed pack: no watering');
  });
}
