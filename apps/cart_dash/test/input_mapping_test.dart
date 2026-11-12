// Input mapping: baseline noise bands, step detection, attribution to the
// step that caused a held change, and the markdown report.
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/controller/change_tracker.dart';
import 'package:cart_dash/src/controller/input_mapping.dart';
import 'package:flutter_test/flutter_test.dart';

final t0 = DateTime(2026, 10, 26, 14);

/// A raw ADC count (unscaled: value null, text is the raw number).
ControllerValue adc(String name, int raw) => ControllerValue(
    name: name, label: name, group: kRawSignalGroup, text: '$raw', raw: raw);

/// A digital input (Off / On label, no numeric value).
ControllerValue di(String name, int raw) => ControllerValue(
    name: name,
    label: name,
    group: 'Digital Input',
    text: raw == 1 ? 'On' : 'Off',
    raw: raw);

/// An enum (gear).
ControllerValue gear(String g) => ControllerValue(
    name: 'GearState',
    label: 'Gear',
    group: 'Monitor',
    text: g,
    raw: const {'N': 0, 'F': 1, 'R': 2}[g]);

/// A scaled reading.
ControllerValue volts(double v) => ControllerValue(
    name: 'DCVoltage',
    label: 'Battery Voltage',
    group: 'Monitor',
    text: v.toStringAsFixed(2),
    value: v,
    unit: 'V',
    raw: (v * 100).round());

ControllerValue hours(int s) => ControllerValue(
    name: 'KeyOnSecs',
    label: 'Key-on seconds',
    group: 'Monitor',
    text: '$s',
    value: s,
    unit: 's',
    raw: s);

/// Noise pattern at rest for BrakeAI1 (36–72, like the bench).
const restAi = [54, 36, 61, 72, 47, 58];
const restV = [49.30, 49.28, 49.31, 49.29, 49.30, 49.31];

/// A readout at poll [i] with the given overrides.
ControllerReadout poll(int i,
    {int? ai, String g = 'N', int brakeDi = 1, double? v, int? park}) {
  return ControllerReadout(readAt: t0.add(Duration(seconds: 2 * i)), values: [
    adc('BrakeAI1', ai ?? restAi[i % restAi.length]),
    di('BrakeDI', brakeDi),
    gear(g),
    volts(v ?? restV[i % restV.length]),
    hours(1000 + 2 * i),
    if (park != null) di('ParkDI', park),
  ]);
}

WindowStats window(Iterable<ControllerReadout> rs) {
  final w = WindowStats();
  for (final r in rs) {
    w.add(r);
  }
  return w;
}

WindowStats rest([int from = 0]) =>
    window([for (var i = from; i < from + 6; i++) poll(i)]);

List<String> names(Iterable<StepFinding> fs) => [for (final f in fs) f.name];

void main() {
  group('baseline stats', () {
    test('numeric band, categorical set, raw counts as numbers', () {
      final b = rest();
      final ai = b['BrakeAI1']!;
      expect(ai.numeric, isTrue);
      expect(ai.min, 36);
      expect(ai.max, 72);
      expect(ai.mean, closeTo(54.67, 0.01));
      expect(ai.describe(), '36–72');
      expect(b['BrakeDI']!.numeric, isFalse);
      expect(b['BrakeDI']!.describe(), 'On');
      expect(b['DCVoltage']!.describe(), '49.28–49.31 V');
      expect(b.polls, 6);
    });

    test('noisy lists what moved at rest; a steady counter is drift', () {
      final b = rest();
      expect(
          names(b.noisy.map((s) => StepFinding(
              kind: FindingKind.changed,
              name: s.name,
              label: s.label,
              group: s.group,
              score: 0,
              baseline: s,
              step: s))),
          containsAll(['BrakeAI1', 'DCVoltage', 'KeyOnSecs']));
      expect(b['KeyOnSecs']!.steadyDrift, isTrue);
      expect(b['BrakeAI1']!.steadyDrift, isFalse);
      expect(b['BrakeDI']!.moved, isFalse);
    });

    test('margin: k × range, display-step floor, relative floor', () {
      const c = DetectionConfig();
      final b = rest();
      expect(marginFor(b['BrakeAI1']!, c), 72); // 2 × 36
      // Voltage: 2 × 0.03 = 0.06 vs 2 % of 49.31 = 0.986 → relative wins.
      expect(marginFor(b['DCVoltage']!, c), closeTo(0.986, 0.001));
    });
  });

  group('detection', () {
    test('noise only stays quiet', () {
      final b = rest();
      // Same jitter, shifted phase, a bit later.
      final s = window([for (var i = 10; i < 14; i++) poll(i)]);
      final f = analyzeStep(b, s, null);
      expect(f, isEmpty);
    });

    test('a 0→1 digital flip is caught', () {
      final b = window([for (var i = 0; i < 6; i++) poll(i, park: 0)]);
      final s = window([for (var i = 6; i < 10; i++) poll(i, park: 1)]);
      final f = analyzeStep(b, s, null);
      expect(names(f), ['ParkDI']);
      expect(f.single.kind, FindingKind.changed);
      expect(f.single.summary, 'ParkDI: Off → On');
    });

    test('an analog jump far beyond the noise is caught and ranked', () {
      final b = rest();
      final s = window([
        for (var i = 6; i < 10; i++) poll(i, ai: 410 + (i % 3) * 10),
      ]);
      final f = analyzeStep(b, s, null);
      expect(names(f), ['BrakeAI1']);
      expect(f.single.summary, 'BrakeAI1: 36–72 → 410–430');
      // (430 − 72) / 72 ≈ 4.97.
      expect(f.single.score, closeTo(4.97, 0.01));
    });

    test('a small drift inside the margin is not flagged', () {
      final b = rest();
      final s = window([
        // AI drifts to 80–100 (beyond max 72 by < 72); voltage sags 0.2 V
        // (beyond min by < 2 %).
        for (var i = 6; i < 10; i++) poll(i, ai: 80 + 5 * (i % 4), v: 49.08),
      ]);
      expect(analyzeStep(b, s, null), isEmpty);
    });

    test('ranking: a digital flip and a big analog move, highest first', () {
      final b = window([for (var i = 0; i < 6; i++) poll(i, park: 0)]);
      final s = window([
        for (var i = 6; i < 10; i++) poll(i, park: 1, ai: 300),
      ]);
      final f = analyzeStep(b, s, null);
      expect(names(f), ['ParkDI', 'BrakeAI1']);
      expect(f.first.score, greaterThan(f.last.score));
    });

    test('a held change is credited to the step that caused it', () {
      final b = rest();
      final steps = [
        for (final m in kDefaultMappingSteps.take(5)) StepResult(m),
      ];
      // reverse, neutral, drive, brake held (still in drive), brake off.
      final windows = [
        window([for (var i = 10; i < 14; i++) poll(i, g: 'R')]),
        window([for (var i = 20; i < 24; i++) poll(i, g: 'N')]),
        window([for (var i = 30; i < 34; i++) poll(i, g: 'F')]),
        window([for (var i = 40; i < 44; i++) poll(i, g: 'F', ai: 420)]),
        window([for (var i = 50; i < 54; i++) poll(i, g: 'F')]),
      ];
      for (final (i, r) in steps.indexed) {
        r
          ..status = StepStatus.done
          ..stats = windows[i];
      }
      analyzeAll(b, steps);

      expect(names(steps[0].responders), ['GearState']); // N → R
      expect(steps[1].responders, isEmpty); // back to N = rest
      expect(names(steps[1].returned), ['GearState']);
      expect(names(steps[2].responders), ['GearState']); // R/N → F
      // Brake: only the brake signal; the gear is held from "drive".
      expect(names(steps[3].responders), ['BrakeAI1']);
      expect(names(steps[3].carried), ['GearState']);
      // Release: the brake signal returns to rest, gear still held.
      expect(steps[4].responders, isEmpty);
      expect(names(steps[4].returned), ['BrakeAI1']);
      expect(names(steps[4].carried), ['GearState']);
    });

    test('skipped steps are passed over for attribution', () {
      final b = rest();
      final steps = [
        for (final m in kDefaultMappingSteps.take(3)) StepResult(m),
      ];
      steps[0]
        ..status = StepStatus.done
        ..stats = window([for (var i = 10; i < 14; i++) poll(i, g: 'R')]);
      steps[1].status = StepStatus.skipped;
      steps[2]
        ..status = StepStatus.done
        ..stats = window([for (var i = 30; i < 34; i++) poll(i, g: 'R')]);
      analyzeAll(b, steps);
      expect(steps[1].findings, isEmpty);
      // Same as step 0 (the last done one): carried, not a responder.
      expect(names(steps[2].carried), ['GearState']);
      expect(steps[2].responders, isEmpty);
    });

    test('a steady counter is never a responder', () {
      final b = rest();
      // Much later: the counter is far beyond its rest band.
      final s = window([for (var i = 500; i < 504; i++) poll(i)]);
      expect(analyzeStep(b, s, null), isEmpty);
    });
  });

  group('report', () {
    test('markdown: responders, no response, skipped, noise table', () {
      final b = rest();
      final steps = [
        for (final m in kDefaultMappingSteps.take(5)) StepResult(m),
      ];
      steps[0]
        ..status = StepStatus.done
        ..stats = window([for (var i = 10; i < 14; i++) poll(i)]);
      steps[1].status = StepStatus.skipped;
      steps[3]
        ..status = StepStatus.done
        ..stats = window([for (var i = 40; i < 44; i++) poll(i, ai: 420)]);
      steps[4]
        ..status = StepStatus.done
        ..stats = WindowStats(); // link dropped
      analyzeAll(b, steps);
      final md = formatReport(baseline: b, results: steps, generatedAt: t0);
      expect(md, contains('# Cart Dash input mapping'));
      expect(md, contains('- Shift to Reverse: no register responded'));
      expect(md, contains('- Shift to Neutral: skipped'));
      expect(md, contains('- Shift to Drive / Forward: not run'));
      expect(md, contains('- Brake pedal held: BrakeAI1: 36–72 → 420'));
      expect(md, contains('- Brake released: no readings arrived'));
      expect(md, contains('| BrakeAI1 | Raw Signal | 36–72 | 54.7 |  |'));
      expect(md, contains('steady drift (ignored)'));
      expect(reportFileStamp(t0), '20261026-140000');
    });
  });

  group('change tracker extras (compact Changes view)', () {
    test('latest, observed min/max and moved-in-last-poll', () {
      final tr = ControllerChangeTracker();
      tr.ingest(poll(0, v: 49.30));
      tr.ingest(poll(1, v: 46.00));
      tr.ingest(poll(2, v: 46.05)); // sub-epsilon: frozen current, live latest
      final c = {
        for (final x in tr.changesWithin(
            t0.add(const Duration(seconds: 4)), const Duration(days: 1)))
          x.name: x
      };
      final dc = c['DCVoltage']!;
      expect(dc.current.text, '46.00');
      expect(dc.latest.text, '46.05');
      expect(dc.min, 46.00);
      expect(dc.max, 49.30);
      expect(dc.changedLastPoll, isFalse);
      tr.ingest(poll(3, v: 49.0));
      final again = tr
          .changesWithin(
              t0.add(const Duration(seconds: 6)), const Duration(days: 1))
          .firstWhere((x) => x.name == 'DCVoltage');
      expect(again.changedLastPoll, isTrue);
    });
  });
}
