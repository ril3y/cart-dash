import 'dart:io';

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/controller/tuning_baseline_file.dart';
import 'package:flutter_test/flutter_test.dart';

// The drive-mode baseline file: atomic, committed only after a successful
// write, and any problem latches a fault that blocks writes (Codex's
// write-path review, finding 4).
void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('tuning_baseline'));
  tearDown(() => dir.deleteSync(recursive: true));

  TuningBaseline baseline() => TuningBaseline(
        key: kOwnerControllerProfile.key,
        vector: kOwnerControllerProfile.reference,
        calibration: kOwnerControllerProfile.referenceCalibration,
        recordedAt: DateTime(2026, 11, 26),
        provenance: 'test',
      );

  test('a fresh unit: never written, no baseline, durable, healthy', () {
    final f = TuningBaselineFile(dir.path);
    expect(f.everWritten, isFalse);
    expect(f.load(), isNull);
    expect(f.durable, isTrue);
    expect(f.fault, isNull);
  });

  test('round trip across a restart', () {
    final f = TuningBaselineFile(dir.path)
      ..record(baseline())
      ..markWritten();
    expect(f.everWritten, isTrue);
    final g = TuningBaselineFile(dir.path);
    expect(g.fault, isNull);
    expect(g.everWritten, isTrue);
    expect(g.load()!.vector, kOwnerControllerProfile.reference);
    expect(File('${dir.path}/tuning_baseline.json.tmp').existsSync(), isFalse,
        reason: 'renamed into place');
  });

  test(
      'an unwritable destination: the first markWritten throws, and so does '
      'every later one (never a silent success)', () {
    Directory('${dir.path}/tuning_baseline.json').createSync(); // a directory
    final f = TuningBaselineFile(dir.path);
    expect(f.markWritten, throwsA(anything));
    expect(f.markWritten, throwsA(anything));
    expect(f.fault, isNotNull);
    expect(f.everWritten, isTrue, reason: 'a fault counts as written');
    expect(() => f.record(baseline()), throwsA(anything));
    expect(f.load(), isNull);
  });

  test('a failed record keeps nothing in memory', () {
    final f = TuningBaselineFile(dir.path);
    Directory('${dir.path}/tuning_baseline.json').createSync();
    expect(() => f.record(baseline()), throwsA(anything));
    expect(f.load(), isNull);
  });

  for (final (name, content) in [
    ('empty object', '{}'),
    ('not JSON', 'nope'),
    ('wrong version', '{"version":2,"everWritten":false,"baseline":null}'),
    ('missing baseline key', '{"version":1,"everWritten":false}'),
    ('bad baseline', '{"version":1,"everWritten":false,"baseline":{}}'),
  ]) {
    test('unexpected content ($name): a fault, never "never written"', () {
      File('${dir.path}/tuning_baseline.json').writeAsStringSync(content);
      final f = TuningBaselineFile(dir.path);
      expect(f.fault, isNotNull);
      expect(f.everWritten, isTrue);
      expect(f.load(), isNull);
      expect(f.markWritten, throwsA(anything));
    });
  }
}
