import 'dart:math' as math;

import 'package:cart_core/cart_core.dart';

/// Input mapping: a guided bring-up that finds which controller reading
/// responds to each physical cart input (gear, brake, park brake, throttle,
/// key).
///
/// Plain Dart (no Flutter): the wizard UI feeds it [ControllerReadout]s from
/// the shared live poll; this file holds the statistics, the detection and
/// the report text. It only observes readings — nothing here writes to the
/// controller.
///
/// ## How it works
///
/// 1. **Baseline.** With the cart left alone, every reading's samples are
///    collected into a [ReadingStats]: min / max / mean for numbers, the set
///    of values seen for enums and digital inputs. That is the reading's
///    resting noise band. Raw Signal readings (unscaled ADC counts that
///    jitter at rest) are included and judged against their own band.
/// 2. **Steps.** The owner does one thing (shift to R, hold the brake, ...)
///    and the same stats are collected while it is held.
/// 3. **Detection** ([analyzeStep]), per reading:
///
///    * numeric: the step is outside the baseline band when its extreme is
///      beyond baseline min/max by more than the margin
///          margin = max(k × baselineRange,
///                       absFloorSteps × resolution,
///                       relFloor × |baseline magnitude|)
///      with defaults k = 2, absFloorSteps = 3 (three display steps, e.g.
///      3 counts for a raw ADC value or 0.03 V for a 0.01 V reading) and
///      relFloor = 2 % (the same relative floor as the Changes view). Score
///      = how far beyond the band ÷ margin, so a flagged reading scores > 1
///      and readings of different scales rank together;
///    * categorical (enum / digital / text): flagged when the step shows a
///      value never seen in the baseline; scored [DetectionConfig
///      .categoricalScore] (a decisive flip ranks above all but huge analog
///      moves).
///
///    A flagged reading is credited to the step only if it also differs from
///    the **previous** (non-skipped) step by the same rule. A held change
///    (gear still in Drive while the brake is pressed) is therefore listed as
///    "carried" rather than as a brake responder. A reading that differs from
///    the previous step but is back inside its baseline band is listed as
///    "returned to rest" (e.g. the brake signal on "Release the brake").
///
///    Readings that drift steadily at rest (strictly monotonic baseline at a
///    steady rate, e.g. timers and hour counters, outside the Raw Signal
///    group) are excluded from responders and listed as drifting.

/// Display group of the unscaled ADC readings.
const String kRawSignalGroup = 'Raw Signal';

/// Tunables for [analyzeStep]; see the library comment.
class DetectionConfig {
  const DetectionConfig({
    this.k = 2.0,
    this.absFloorSteps = 3,
    this.relFloor = 0.02,
    this.categoricalScore = 10,
    this.topN = 5,
  });

  /// Margin as a multiple of the baseline range (resting noise).
  final double k;

  /// Absolute margin floor, in display-resolution steps.
  final double absFloorSteps;

  /// Relative margin floor, as a fraction of the baseline magnitude.
  final double relFloor;

  /// Score given to a categorical reading showing a new value.
  final double categoricalScore;

  /// How many responders the report lists per step.
  final int topN;

  String describe() =>
      'numeric: outside baseline min/max by more than max(${_g(k)} × '
      'baseline range, ${_g(absFloorSteps)} display steps, '
      '${_g(relFloor * 100)} % of magnitude); score = excess ÷ margin. '
      'Enum/digital: a value not seen in the baseline (score '
      '${_g(categoricalScore)}). A change also has to differ from the '
      'previous step to be credited to this step.';
}

/// A numeric sample of [v]: its scaled value; for an unscaled reading whose
/// text is just the raw register, the raw value; else null (categorical).
num? numericOf(ControllerValue v) {
  if (v.value != null) return v.value;
  final r = v.raw;
  if (r != null && v.text.trim() == '$r') return r;
  return null;
}

/// Number of decimals in a display text like "48.65" (0 for "36" or "On").
int _decimalsOf(String text) {
  final m = RegExp(r'^-?\d+\.(\d+)$').firstMatch(text.trim());
  return m == null ? 0 : m.group(1)!.length;
}

/// Samples of one reading over a window (the baseline or one step).
class ReadingStats {
  ReadingStats(ControllerValue first)
      : name = first.name,
        label = first.label,
        group = first.group,
        unit = first.unit;

  final String name;
  final String label;
  final String group;
  final String? unit;

  /// Numeric samples, in arrival order.
  final List<double> samples = [];

  /// Categorical values seen (display text → count), in first-seen order.
  final Map<String, int> categories = {};

  /// True once any sample had no numeric value (enum / digital / text).
  bool categorical = false;

  int decimals = 0;
  int count = 0;

  void add(ControllerValue v) {
    count++;
    final n = numericOf(v);
    if (n == null) {
      categorical = true;
      categories[v.text] = (categories[v.text] ?? 0) + 1;
      return;
    }
    // Keep the categorical view too: a 0/1 register is compared both ways.
    categories[v.text] = (categories[v.text] ?? 0) + 1;
    samples.add(n.toDouble());
    decimals = math.max(decimals, _decimalsOf(v.text));
  }

  bool get numeric => !categorical && samples.isNotEmpty;

  double get min => samples.reduce(math.min);
  double get max => samples.reduce(math.max);
  double get mean => samples.reduce((a, b) => a + b) / samples.length;
  double get range => max - min;

  /// The display resolution (0.01 for "48.65", 1 for "36").
  double get resolution => math.pow(10, -decimals).toDouble();

  /// Moved at rest: a numeric range, or more than one value seen.
  bool get moved => numeric ? range > 0 : categories.length > 1;

  /// Strictly monotonic at a steady rate over ≥ 4 samples, outside the Raw
  /// Signal group: a timer or counter, not an input.
  bool get steadyDrift {
    if (!numeric || group == kRawSignalGroup || samples.length < 4) {
      return false;
    }
    final d = [
      for (var i = 1; i < samples.length; i++) samples[i] - samples[i - 1]
    ];
    final up = d.every((x) => x > 0), down = d.every((x) => x < 0);
    if (!up && !down) return false;
    final mags = d.map((x) => x.abs()).toList()..sort();
    final med = mags[mags.length ~/ 2];
    return mags.every((m) => m >= med / 3 && m <= med * 3);
  }

  /// "36–72 V", "49.30 V", "Off", "N, R".
  String describe() {
    if (!numeric) {
      final c = categories.keys.toList();
      return c.isEmpty ? '—' : c.join(', ');
    }
    final u = unit == null ? '' : ' $unit';
    final lo = _fmt(min), hi = _fmt(max);
    if (lo == hi) return '$lo$u';
    // "-160 … 144": an en dash next to a minus sign reads as a subtraction.
    return min < 0 ? '$lo … $hi$u' : '$lo–$hi$u';
  }

  String _fmt(double x) => x.toStringAsFixed(decimals);
}

/// Every reading's [ReadingStats] over one window.
class WindowStats {
  final Map<String, ReadingStats> readings = {};
  int polls = 0;
  DateTime? firstAt, lastAt;
  String? table;

  void add(ControllerReadout r) {
    polls++;
    firstAt ??= r.readAt;
    lastAt = r.readAt;
    table ??= r.table;
    for (final v in r.values) {
      (readings[v.name] ??= ReadingStats(v)).add(v);
    }
  }

  ReadingStats? operator [](String name) => readings[name];

  /// Readings that moved at rest, noisiest (relative to magnitude) first.
  List<ReadingStats> get noisy {
    final out = [
      for (final s in readings.values)
        if (s.moved) s
    ];
    double rel(ReadingStats s) => s.numeric
        ? s.range / math.max(s.mean.abs(), s.resolution)
        : double.infinity;
    out.sort((a, b) => rel(b).compareTo(rel(a)));
    return out;
  }
}

/// What a step did to one reading.
enum FindingKind {
  /// Outside the baseline band and different from the previous step.
  changed,

  /// Outside the baseline band, but the same as the previous step (a change
  /// held over from an earlier step).
  carried,

  /// Different from the previous step and back inside the baseline band.
  returned,
}

class StepFinding {
  const StepFinding({
    required this.kind,
    required this.name,
    required this.label,
    required this.group,
    required this.score,
    required this.baseline,
    required this.step,
    this.previous,
  });

  final FindingKind kind;
  final String name;
  final String label;
  final String group;

  /// How far outside the reference band, normalised (> 1 when flagged).
  final double score;

  /// The reading at rest (null when it was not in the baseline).
  final ReadingStats? baseline;
  final ReadingStats step;

  /// The reading in the previous step (null when compared to the baseline).
  final ReadingStats? previous;

  /// "BrakeAI1: 36–72 → 410–430".
  String get summary =>
      '$name: ${baseline?.describe() ?? '(absent)'} → ${step.describe()}';
}

/// Margin around [b]'s band (see the library comment).
double marginFor(ReadingStats b, DetectionConfig c) => [
      c.k * b.range,
      c.absFloorSteps * b.resolution,
      c.relFloor * math.max(b.min.abs(), b.max.abs()),
    ].reduce(math.max);

/// Normalised distance of [s] outside reference [ref] (0 inside the band;
/// > 1 is flagged), measuring the margin from [noise] (the baseline).
double _numericScore(
    ReadingStats s, ReadingStats ref, ReadingStats noise, DetectionConfig c) {
  final excess = math.max(0.0, math.max(s.max - ref.max, ref.min - s.min));
  return excess / marginFor(noise, c);
}

/// Distance between [s]'s band and [ref]'s band (0 when they overlap).
double _bandGap(
    ReadingStats s, ReadingStats ref, ReadingStats noise, DetectionConfig c) {
  final gap = math.max(0.0, math.max(s.min - ref.max, ref.min - s.max));
  return gap / marginFor(noise, c);
}

bool _hasNewCategory(ReadingStats s, ReadingStats ref) =>
    s.categories.keys.any((k) => !ref.categories.containsKey(k));

/// The findings of one step against [baseline], attributed against
/// [previous] (the last completed step; null for the first, which is then
/// compared to the baseline only). Sorted by score, highest first.
List<StepFinding> analyzeStep(
  WindowStats baseline,
  WindowStats step,
  WindowStats? previous, [
  DetectionConfig c = const DetectionConfig(),
]) {
  final out = <StepFinding>[];
  for (final s in step.readings.values) {
    final b = baseline[s.name];
    final p = previous?[s.name];
    if (b == null) {
      // Appeared since the baseline (a display condition switched on).
      if (p == null || previous == null) {
        out.add(StepFinding(
            kind: FindingKind.changed,
            name: s.name,
            label: s.label,
            group: s.group,
            score: c.categoricalScore,
            baseline: null,
            step: s,
            previous: p));
      }
      continue;
    }
    if (b.steadyDrift) continue;

    final numeric = s.numeric && b.numeric && (p == null || p.numeric);
    double vsBase, vsPrev;
    if (numeric) {
      vsBase = _numericScore(s, b, b, c);
      vsPrev = p == null ? vsBase : _bandGap(s, p, b, c);
    } else {
      vsBase = _hasNewCategory(s, b) ? c.categoricalScore : 0;
      vsPrev =
          p == null ? vsBase : (_hasNewCategory(s, p) ? c.categoricalScore : 0);
    }
    final outside = vsBase > 1;
    final movedFromPrev = previous == null ? outside : vsPrev > 1;

    FindingKind? kind;
    if (outside && movedFromPrev) {
      kind = FindingKind.changed;
    } else if (outside) {
      kind = FindingKind.carried;
    } else if (movedFromPrev && p != null) {
      kind = FindingKind.returned;
    }
    if (kind == null) continue;
    out.add(StepFinding(
        kind: kind,
        name: s.name,
        label: s.label,
        group: s.group,
        score: kind == FindingKind.returned ? vsPrev : vsBase,
        baseline: b,
        step: s,
        previous: p));
  }
  out.sort((a, b) => b.score.compareTo(a.score));
  return out;
}

// ---------------------------------------------------------------- steps --

/// One guided action.
class MappingStep {
  const MappingStep({
    required this.id,
    required this.title,
    required this.instruction,
    this.duration = const Duration(seconds: 8),
    this.minPolls = 4,
    this.optional = false,
    this.note,
  });

  final String id;
  final String title;
  final String instruction;
  final Duration duration;
  final int minPolls;
  final bool optional;

  /// A safety / caveat line shown with the step.
  final String? note;
}

const kBaselineDuration = Duration(seconds: 10);
const kBaselineMinPolls = 5;

const kDefaultMappingSteps = <MappingStep>[
  MappingStep(
      id: 'reverse',
      title: 'Shift to Reverse',
      instruction: 'Put the cart in Reverse and leave it there, then press '
          'Start. Keep it in Reverse until the countdown ends.'),
  MappingStep(
      id: 'neutral',
      title: 'Shift to Neutral',
      instruction: 'Put the cart in Neutral, then press Start.'),
  MappingStep(
      id: 'drive',
      title: 'Shift to Drive / Forward',
      instruction: 'Put the cart in Drive (Forward), then press Start.'),
  MappingStep(
      id: 'brake_on',
      title: 'Brake pedal held',
      instruction: 'Press the brake pedal and HOLD it down, then press '
          'Start. Keep holding until the countdown ends.'),
  MappingStep(
      id: 'brake_off',
      title: 'Brake released',
      instruction: 'Release the brake pedal fully, then press Start.'),
  MappingStep(
      id: 'park_on',
      title: 'Parking brake on',
      instruction: 'Engage the parking brake, then press Start.'),
  MappingStep(
      id: 'park_off',
      title: 'Parking brake off',
      instruction: 'Release the parking brake, then press Start.'),
  MappingStep(
      id: 'throttle_on',
      title: 'Throttle held (gently)',
      instruction: 'With the cart in Neutral or the brake held, press the '
          'throttle GENTLY and hold it, then press Start.',
      note: 'The cart may move. Chock the wheels or hold the brake; you are '
          'responsible for the cart while doing this.'),
  MappingStep(
      id: 'throttle_off',
      title: 'Throttle released',
      instruction: 'Release the throttle, then press Start.'),
  MappingStep(
      id: 'key_cycle',
      title: 'Key off, then on',
      instruction: 'Turn the key off, wait a moment, turn it back on, then '
          'press Start.',
      duration: Duration(seconds: 15),
      minPolls: 2,
      optional: true,
      note: 'The controller may drop the link while the key is off; the '
          'step records whatever arrives once it is back.'),
];

/// How a step ended.
enum StepStatus { pending, done, skipped }

/// A step and what was recorded for it.
class StepResult {
  StepResult(this.step);

  final MappingStep step;
  StepStatus status = StepStatus.pending;
  WindowStats? stats;
  List<StepFinding> findings = const [];

  List<StepFinding> get responders => [
        for (final f in findings)
          if (f.kind == FindingKind.changed) f
      ];
  List<StepFinding> get carried => [
        for (final f in findings)
          if (f.kind == FindingKind.carried) f
      ];
  List<StepFinding> get returned => [
        for (final f in findings)
          if (f.kind == FindingKind.returned) f
      ];
}

/// Re-runs detection for every done step, in order, each attributed against
/// the last done step before it (skipped and pending steps are passed over).
void analyzeAll(WindowStats baseline, List<StepResult> results,
    [DetectionConfig c = const DetectionConfig()]) {
  WindowStats? prev;
  for (final r in results) {
    if (r.status != StepStatus.done || r.stats == null) {
      r.findings = const [];
      continue;
    }
    r.findings = analyzeStep(baseline, r.stats!, prev, c);
    prev = r.stats;
  }
}

// --------------------------------------------------------------- report --

String _g(double x) =>
    x == x.roundToDouble() ? x.toStringAsFixed(0) : x.toString();

String _two(int n) => n.toString().padLeft(2, '0');

String _stamp(DateTime t) => '${t.year}-${_two(t.month)}-${_two(t.day)} '
    '${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}';

/// File-name stamp: 20261026-140215.
String reportFileStamp(DateTime t) => '${t.year}${_two(t.month)}${_two(t.day)}-'
    '${_two(t.hour)}${_two(t.minute)}${_two(t.second)}';

String _findingLine(StepFinding f) {
  final score = f.score >= 100 ? '≫' : f.score.toStringAsFixed(1);
  return switch (f.kind) {
    FindingKind.changed =>
      '- **${f.name}** (${f.label}, ${f.group}): ${f.baseline?.describe() ?? '(absent at rest)'} → '
          '${f.step.describe()}  _score ${score}_',
    FindingKind.carried =>
      '- ${f.name}: ${f.baseline?.describe()} → ${f.step.describe()} '
          '(already so in the previous step)',
    FindingKind.returned =>
      '- ${f.name}: ${f.previous?.describe()} → ${f.step.describe()} '
          '(rest ${f.baseline?.describe()})',
  };
}

/// The markdown report.
String formatReport({
  required WindowStats baseline,
  required List<StepResult> results,
  required DateTime generatedAt,
  DetectionConfig config = const DetectionConfig(),
}) {
  final b = StringBuffer()
    ..writeln('# Cart Dash input mapping')
    ..writeln()
    ..writeln('- Generated: ${_stamp(generatedAt)}')
    ..writeln('- Controller table: ${baseline.table ?? 'unknown'}')
    ..writeln('- Baseline: ${baseline.polls} polls, '
        '${baseline.readings.length} readings')
    ..writeln('- Detection: ${config.describe()}')
    ..writeln()
    ..writeln('## Summary')
    ..writeln();
  for (final r in results) {
    b.write('- ${r.step.title}: ');
    if (r.status == StepStatus.skipped) {
      b.writeln('skipped');
    } else if (r.status == StepStatus.pending) {
      b.writeln('not run');
    } else if ((r.stats?.polls ?? 0) == 0) {
      b.writeln('no readings arrived (link dropped?)');
    } else {
      final top = r.responders.take(3).map((f) => f.summary).toList();
      final ret = r.returned.take(2).map((f) => '${f.name} back to rest');
      b.writeln(top.isEmpty && ret.isEmpty
          ? 'no register responded'
          : [...top, ...ret].join('; '));
    }
  }
  b
    ..writeln()
    ..writeln('## Steps');
  for (final (i, r) in results.indexed) {
    b
      ..writeln()
      ..writeln('### ${i + 1}. ${r.step.title}');
    if (r.status != StepStatus.done) {
      b.writeln(r.status == StepStatus.skipped ? '_Skipped._' : '_Not run._');
      continue;
    }
    final st = r.stats!;
    b
      ..writeln()
      ..writeln('${st.polls} polls.')
      ..writeln();
    if (st.polls == 0) {
      b.writeln('_No readings arrived during this step (link dropped?)._');
      continue;
    }
    final resp = r.responders.take(config.topN * 2).toList();
    if (resp.isEmpty) {
      b.writeln('_No register responded._');
    } else {
      for (final f in resp) {
        b.writeln(_findingLine(f));
      }
    }
    if (r.returned.isNotEmpty) {
      b
        ..writeln()
        ..writeln('Returned to rest:');
      for (final f in r.returned.take(config.topN)) {
        b.writeln(_findingLine(f));
      }
    }
    if (r.carried.isNotEmpty) {
      b
        ..writeln()
        ..writeln('Still changed from an earlier step:');
      for (final f in r.carried.take(config.topN)) {
        b.writeln(_findingLine(f));
      }
    }
  }
  final noisy = baseline.noisy;
  b
    ..writeln()
    ..writeln('## Resting noise (baseline)')
    ..writeln();
  if (noisy.isEmpty) {
    b.writeln('_Nothing moved at rest._');
  } else {
    b
      ..writeln('| Reading | Group | Rest band | Mean | Note |')
      ..writeln('|---|---|---|---|---|');
    for (final s in noisy) {
      final mean = s.numeric ? s.mean.toStringAsFixed(s.decimals + 1) : '';
      final note = s.steadyDrift ? 'steady drift (ignored)' : '';
      b.writeln('| ${s.name} | ${s.group} | ${s.describe()} | $mean | $note |');
    }
  }
  return b.toString();
}
