// The Controller "Changes" view's change-detection logic: feed snapshots,
// assert only the readings that moved surface, the float epsilon holds, and
// rows expire out of the window.
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/controller/change_tracker.dart';
import 'package:flutter_test/flutter_test.dart';

/// An analog reading (scaled numeric value).
ControllerValue analog(String name, num value, {String unit = 'V'}) =>
    ControllerValue(
        name: name,
        label: name,
        group: 'Monitor',
        text: value.toStringAsFixed(2),
        value: value,
        unit: unit,
        raw: (value * 100).round());

/// A digital / enum reading (no numeric value; raw register only).
ControllerValue digital(String name, int raw, String text) => ControllerValue(
    name: name, label: name, group: 'Inputs', text: text, raw: raw);

ControllerReadout snap(DateTime at, List<ControllerValue> values) =>
    ControllerReadout(readAt: at, values: values, table: 'TFW-P0301');

void main() {
  final t0 = DateTime(2026, 10, 18, 12);
  DateTime at(int seconds) => t0.add(Duration(seconds: seconds));

  test('first snapshot is a baseline: nothing surfaces', () {
    final tr = ControllerChangeTracker();
    tr.ingest(
        snap(t0, [analog('DCVoltage', 49.3), digital('BrakeDI', 1, 'On')]));
    expect(tr.changesWithin(t0, const Duration(seconds: 5)), isEmpty);
  });

  test('only changed readings surface, newest first', () {
    final tr = ControllerChangeTracker();
    tr.ingest(snap(at(0), [
      analog('DCVoltage', 49.3),
      analog('MotorTemp', 30, unit: '°C'),
      digital('BrakeDI', 1, 'On'),
    ]));
    // t1: voltage sags well past epsilon; temp unchanged.
    tr.ingest(snap(at(1), [
      analog('DCVoltage', 46.0),
      analog('MotorTemp', 30, unit: '°C'),
      digital('BrakeDI', 1, 'On'),
    ]));
    // t2: the brake bit flips — the most recent change.
    tr.ingest(snap(at(2), [
      analog('DCVoltage', 46.0),
      analog('MotorTemp', 30, unit: '°C'),
      digital('BrakeDI', 0, 'Off'),
    ]));

    final changes = tr.changesWithin(at(2), const Duration(seconds: 10));
    expect(changes.map((c) => c.name), ['BrakeDI', 'DCVoltage']);
    expect(changes.map((c) => c.name), isNot(contains('MotorTemp')));

    // old → new is preserved from the pre-change value.
    final brake = changes.first;
    expect(brake.previous.text, 'On');
    expect(brake.current.text, 'Off');
    final volts = changes[1];
    expect(volts.previous.value, 49.3);
    expect(volts.current.value, 46.0);
  });

  test('float epsilon: sub-threshold jitter is ignored, a real move is not',
      () {
    final tr = ControllerChangeTracker();
    tr.ingest(
        snap(at(0), [analog('DCVoltage', 49.30), analog('Current', 0.0)]));
    // Pack ~49 V: epsilon = 0.1 + 0.02*49.3 ≈ 1.09 V. A 0.3 V wobble and a
    // 0.05 A current tick are both noise.
    tr.ingest(
        snap(at(1), [analog('DCVoltage', 49.60), analog('Current', 0.05)]));
    expect(tr.changesWithin(at(1), const Duration(seconds: 5)), isEmpty);

    // A 2.7 V sag and a 0.5 A draw both clear their thresholds.
    tr.ingest(snap(at(2), [analog('DCVoltage', 52.0), analog('Current', 0.5)]));
    final changes = tr.changesWithin(at(2), const Duration(seconds: 5));
    expect(changes.map((c) => c.name).toSet(), {'DCVoltage', 'Current'});
  });

  test('digital readings count any change (no epsilon)', () {
    final tr = ControllerChangeTracker();
    tr.ingest(snap(at(0), [digital('FwdDI', 0, 'Off')]));
    tr.ingest(snap(at(1), [digital('FwdDI', 1, 'On')]));
    expect(tr.changesWithin(at(1), const Duration(seconds: 5)).single.name,
        'FwdDI');
  });

  test('window expiry: a change ages off the list', () {
    final tr = ControllerChangeTracker();
    tr.ingest(snap(at(0), [digital('BrakeDI', 1, 'On')]));
    tr.ingest(snap(at(1), [digital('BrakeDI', 0, 'Off')]));
    const window = Duration(seconds: 5);
    // Within the window (changed at t1=1s; look at 1s and 6s).
    expect(tr.changesWithin(at(1), window), hasLength(1));
    expect(tr.changesWithin(at(6), window), hasLength(1)); // exactly 5 s old
    // Past it.
    expect(tr.changesWithin(at(7), window), isEmpty);
  });

  test('a configurable epsilon can be tightened', () {
    final tr = ControllerChangeTracker(absEpsilon: 0.0, relEpsilon: 0.0);
    tr.ingest(snap(at(0), [analog('Current', 0.0)]));
    tr.ingest(snap(at(1), [analog('Current', 0.01)]));
    expect(tr.changesWithin(at(1), const Duration(seconds: 5)), hasLength(1));
  });
}
