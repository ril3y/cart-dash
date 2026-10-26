import 'dart:async';
import 'dart:io';

import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../bus_model.dart';
import '../controller/controller_store.dart';
import '../controller/input_mapping.dart';
import '../dash_controller.dart';

/// Writes the report and returns where it went.
typedef ReportWriter = Future<String> Function(String fileName, String text);

/// Default [ReportWriter]: the app's external files dir on Android
/// (`/sdcard/Android/data/<package>/files`, which `adb pull` can reach),
/// else the documents dir.
Future<String> writeMappingReport(String fileName, String text) async {
  Directory? dir;
  if (Platform.isAndroid) {
    try {
      dir = await getExternalStorageDirectory();
    } on Object {
      dir = null;
    }
  }
  dir ??= await getApplicationDocumentsDirectory();
  final f = File('${dir.path}/$fileName');
  await f.writeAsString(text);
  return f.path;
}

/// One dense line: name, label (faint), current value, range, change dot.
/// Fixed height and column widths, so a list of them stays put while the
/// values tick.
class ReadingLine extends StatelessWidget {
  const ReadingLine({
    super.key,
    required this.name,
    required this.label,
    required this.value,
    required this.range,
    this.marked = false,
    this.valueKey,
  });

  static const double height = 30;

  final String name;
  final String label;
  final String value;
  final String range;
  final bool marked;
  final Key? valueKey;

  /// The value text of [v] with its unit.
  static String valueText(ControllerValue v) =>
      '${v.text}${v.unit == null ? '' : ' ${v.unit}'}';

  /// "[36–72]" from a min / max seen, at [v]'s display decimals.
  static String rangeText(ControllerValue v, double? min, double? max) {
    if (min == null || max == null) return '';
    final m = RegExp(r'\.(\d+)$').firstMatch(v.text.trim());
    final d = m == null ? 0 : m.group(1)!.length;
    final lo = min.toStringAsFixed(d), hi = max.toStringAsFixed(d);
    if (lo == hi) return '[$lo]';
    return min < 0 ? '[$lo … $hi]' : '[$lo–$hi]';
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final base = t.caption.copyWith(height: 1.1);
    return SizedBox(
      height: height,
      child: LayoutBuilder(builder: (context, c) {
        // The Controller pane is ~510 px wide on the head unit: name, value,
        // range and dot there; the label joins in when there is room.
        final wide = c.maxWidth >= 760;
        final valueW = wide ? 170.0 : 104.0;
        final rangeW = wide ? 220.0 : 140.0;
        final nameW = wide ? 230.0 : c.maxWidth - valueW - rangeW - 28;
        return Row(children: [
          SizedBox(
            width: nameW < 40 ? 40 : nameW,
            child: Text(name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    base.copyWith(color: p.text, fontWeight: FontWeight.w600)),
          ),
          if (wide)
            Expanded(
              child: Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: base.copyWith(color: p.textFaint)),
            ),
          SizedBox(
            width: valueW,
            child: Text(value,
                key: valueKey,
                maxLines: 1,
                textAlign: TextAlign.right,
                overflow: TextOverflow.ellipsis,
                style:
                    base.copyWith(color: p.text, fontWeight: FontWeight.w700)),
          ),
          const SizedBox(width: 12),
          SizedBox(
            width: rangeW,
            child: Text(range,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: base),
          ),
          SizedBox(
            width: 16,
            child: Text(marked ? '●' : '',
                textAlign: TextAlign.right,
                style: base.copyWith(color: p.accent, fontSize: 12)),
          ),
        ]);
      }),
    );
  }
}

/// The input mapping wizard: a baseline at rest, then guided steps (gear,
/// brake, park brake, throttle, key), each recorded for a countdown, and a
/// report of which readings responded to which step (see
/// `controller/input_mapping.dart` for the detection rules).
///
/// It only observes: it watches the shared [ControllerStore] live poll in
/// fast mode, and never writes to the controller.
class InputMappingPage extends StatefulWidget {
  const InputMappingPage({
    super.key,
    required this.onClose,
    this.steps = kDefaultMappingSteps,
    this.baselineDuration = kBaselineDuration,
    this.writer = writeMappingReport,
  });

  final VoidCallback onClose;
  final List<MappingStep> steps;
  final Duration baselineDuration;
  final ReportWriter writer;

  @override
  State<InputMappingPage> createState() => _InputMappingPageState();
}

enum _View { steps, report }

class _InputMappingPageState extends State<InputMappingPage> {
  static const _tick = Duration(milliseconds: 250);

  late final List<StepResult> _results = [
    for (final s in widget.steps) StepResult(s)
  ];
  ControllerStore? _store;
  ControllerReadout? _seen;

  WindowStats? _baseline;

  /// -1 is the baseline; 0.. index [_results].
  int _current = -1;

  /// Recording window (null when idle).
  WindowStats? _rec;
  Duration _elapsed = Duration.zero;
  Timer? _timer;

  _View _view = _View.steps;
  String? _savedTo;
  String? _exportError;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final s = context.dash.controllerStore;
    if (!identical(s, _store)) {
      _store?.unwatchLive(fast: true);
      _store?.removeListener(_onStore);
      _store = s
        ..watchLive(fast: true)
        ..addListener(_onStore);
      _seen = s.live;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _store?.unwatchLive(fast: true);
    _store?.removeListener(_onStore);
    super.dispose();
  }

  void _onStore() {
    final live = _store?.live;
    if (live == null || identical(live, _seen)) return;
    _seen = live;
    final rec = _rec;
    if (rec != null) {
      rec.add(live);
      if (mounted) setState(() {});
    }
  }

  MappingStep? get _step => _current < 0 ? null : widget.steps[_current];
  Duration get _duration => _step?.duration ?? widget.baselineDuration;
  int get _minPolls => _step?.minPolls ?? kBaselineMinPolls;
  bool get _recording => _rec != null;

  void _start() {
    _timer?.cancel();
    // Only readouts that arrive after Start count (the one on screen now
    // may predate the action).
    _seen = _store?.live;
    setState(() {
      _rec = WindowStats();
      _elapsed = Duration.zero;
    });
    _timer = Timer.periodic(_tick, (_) => _onTick());
  }

  void _onTick() {
    if (!mounted) return;
    final rec = _rec!;
    setState(() => _elapsed += _tick);
    final due = _elapsed >= _duration;
    // Past the countdown, wait for the minimum number of polls, but not
    // forever (a dropped link, e.g. key off).
    if ((due && rec.polls >= _minPolls) || _elapsed >= _duration * 3) {
      _finish();
    }
  }

  void _cancel() {
    _timer?.cancel();
    setState(() => _rec = null);
  }

  void _finish() {
    _timer?.cancel();
    final rec = _rec!;
    setState(() {
      _rec = null;
      if (_current < 0) {
        _baseline = rec;
        _logNoisy(rec);
      } else {
        _results[_current]
          ..status = StepStatus.done
          ..stats = rec;
      }
      _reanalyze();
    });
  }

  void _logNoisy(WindowStats b) {
    final noisy = b.noisy;
    debugPrint('input mapping: baseline ${b.polls} polls, '
        '${b.readings.length} readings, ${noisy.length} moved at rest');
    for (final s in noisy) {
      debugPrint('input mapping:   ${s.name} (${s.group}) rest ${s.describe()}'
          '${s.numeric ? ' mean ${s.mean.toStringAsFixed(s.decimals + 1)}' : ''}'
          '${s.steadyDrift ? ' steady drift' : ''}');
    }
  }

  void _reanalyze() {
    final b = _baseline;
    if (b != null) analyzeAll(b, _results);
  }

  void _skip() {
    if (_current < 0) return;
    setState(() {
      _results[_current]
        ..status = StepStatus.skipped
        ..stats = null;
      _reanalyze();
      _next();
    });
  }

  void _redo() {
    setState(() {
      if (_current >= 0) {
        _results[_current]
          ..status = StepStatus.pending
          ..stats = null;
        _reanalyze();
      }
    });
  }

  void _next() {
    if (_current + 1 < _results.length) {
      _current++;
    } else {
      _view = _View.report;
    }
  }

  void _select(int i) {
    if (_recording) return;
    if (i >= 0 && _baseline == null) return; // baseline first
    setState(() {
      _current = i;
      _view = _View.steps;
    });
  }

  String _report() => formatReport(
        baseline: _baseline ?? WindowStats(),
        results: _results,
        generatedAt: context.dash.now(),
      );

  Future<void> _export() async {
    final text = _report();
    for (final line in text.split('\n')) {
      debugPrint('input mapping report: $line');
    }
    unawaited(Clipboard.setData(ClipboardData(text: text)));
    final name = 'input_mapping_${reportFileStamp(context.dash.now())}.md';
    try {
      final path = await widget.writer(name, text);
      if (mounted) {
        setState(() {
          _savedTo = path;
          _exportError = null;
        });
      }
    } on Object catch (e) {
      if (mounted) setState(() => _exportError = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final p = context.palette;
    final link = context.bus.text(Keys.ctrlLink);
    final connected = link == 'connected';
    final ms = _store?.lastLiveReadTime?.inMilliseconds;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(
          child: Text(
            connected
                ? 'Which reading responds to each input · read-only'
                    '${ms == null ? '' : ' · full read $ms ms'}'
                : 'Controller link: ${link ?? 'off'} — waiting for it',
            key: const Key('mapping.status'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: t.caption.copyWith(color: connected ? null : p.warn),
          ),
        ),
        const SizedBox(width: 8),
        if (_view == _View.steps)
          OutlinedButton(
            key: const Key('mapping.showReport'),
            onPressed: _baseline == null || _recording
                ? null
                : () => setState(() => _view = _View.report),
            child: const Text('Report'),
          )
        else
          OutlinedButton(
            key: const Key('mapping.showSteps'),
            onPressed: () => setState(() => _view = _View.steps),
            child: const Text('Steps'),
          ),
        const SizedBox(width: 8),
        IconButton(
          key: const Key('mapping.close'),
          tooltip: 'Close',
          onPressed: widget.onClose,
          icon: const Icon(Icons.close),
        ),
      ]),
      const SizedBox(height: 8),
      Expanded(
        child: LayoutBuilder(builder: (context, c) {
          final body = _view == _View.report
              ? _reportView(context)
              : _stepPanel(context);
          if (c.maxWidth >= 800) {
            return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(width: 280, child: _stepList(context)),
                  const SizedBox(width: 16),
                  Expanded(child: body),
                ]);
          }
          // Narrow pane: the steps as a strip of numbered chips on top.
          return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(height: 40, child: _stepStrip(context)),
                const SizedBox(height: 8),
                Expanded(child: body),
              ]);
        }),
      ),
    ]);
  }

  (IconData, Color) _statusIcon(BuildContext context, int i) {
    final p = context.palette;
    if (i < 0) {
      return _baseline == null
          ? (Icons.radio_button_unchecked, p.textFaint)
          : (Icons.check_circle, p.charge);
    }
    final r = _results[i];
    return switch (r.status) {
      StepStatus.pending => (Icons.radio_button_unchecked, p.textFaint),
      StepStatus.done => (
          Icons.check_circle,
          r.responders.isEmpty ? p.warn : p.charge
        ),
      StepStatus.skipped => (Icons.redo, p.textFaint),
    };
  }

  /// Narrow layout: "Rest" then 1..n, each with its status icon.
  Widget _stepStrip(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    return ListView(scrollDirection: Axis.horizontal, children: [
      for (var i = -1; i < _results.length; i++)
        Padding(
          padding: const EdgeInsets.only(right: 4),
          child: InkWell(
            key: Key('mapping.list.$i'),
            onTap: () => _select(i),
            borderRadius: BorderRadius.circular(8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              decoration: BoxDecoration(
                color: i == _current && _view == _View.steps
                    ? p.accent.withValues(alpha: 0.18)
                    : null,
                border: Border.all(color: p.line),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(_statusIcon(context, i).$1,
                    size: 16, color: _statusIcon(context, i).$2),
                const SizedBox(width: 4),
                Text(i < 0 ? 'Rest' : '${i + 1}',
                    style: t.caption.copyWith(color: p.text)),
              ]),
            ),
          ),
        ),
    ]);
  }

  Widget _stepList(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    Widget item(int i, String title, IconData icon, Color color,
        {String? trailing}) {
      final selected = i == _current && _view == _View.steps;
      return InkWell(
        key: Key('mapping.list.$i'),
        onTap: () => _select(i),
        child: Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: selected ? p.accent.withValues(alpha: 0.14) : null,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(children: [
            Icon(icon, size: 18, color: color),
            const SizedBox(width: 8),
            Expanded(
              child: Text(title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.caption.copyWith(color: p.text)),
            ),
            if (trailing != null) Text(trailing, style: t.caption),
          ]),
        ),
      );
    }

    return ListView(children: [
      item(
          -1,
          'Baseline (at rest)',
          _baseline == null ? Icons.radio_button_unchecked : Icons.check_circle,
          _baseline == null ? p.textFaint : p.charge,
          trailing: _baseline == null ? null : '${_baseline!.polls}'),
      for (final (i, r) in _results.indexed)
        item(
          i,
          '${i + 1}. ${r.step.title}',
          switch (r.status) {
            StepStatus.pending => Icons.radio_button_unchecked,
            StepStatus.done => Icons.check_circle,
            StepStatus.skipped => Icons.redo,
          },
          switch (r.status) {
            StepStatus.pending => p.textFaint,
            StepStatus.done => r.responders.isEmpty ? p.warn : p.charge,
            StepStatus.skipped => p.textFaint,
          },
          trailing: r.status == StepStatus.done
              ? (r.responders.isEmpty ? '—' : '${r.responders.length}')
              : null,
        ),
    ]);
  }

  Widget _stepPanel(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final step = _step;
    final result = _current < 0 ? null : _results[_current];
    final done =
        _current < 0 ? _baseline != null : result!.status != StepStatus.pending;
    final title = step?.title ?? 'Baseline: leave the cart alone';
    final instruction = step?.instruction ??
        'Key on, cart parked, hands and feet off every pedal and lever. '
            'Press Start and leave the cart alone until the countdown ends: '
            'this measures how much each reading jitters at rest.';
    final left = _duration - _elapsed;
    final secs = (left.inMilliseconds / 1000).ceil().clamp(0, 999);

    final children = <Widget>[
      Text(title, key: const Key('mapping.title'), style: t.numberM),
      const SizedBox(height: 6),
      Text(instruction, style: t.small.copyWith(color: p.text)),
      if (step?.note != null) ...[
        const SizedBox(height: 8),
        Container(
          key: const Key('mapping.note'),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            border: Border.all(color: p.warn),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(children: [
            Icon(Icons.warning_amber_rounded, color: p.warn, size: 20),
            const SizedBox(width: 8),
            Expanded(
                child: Text(step!.note!,
                    style: t.caption.copyWith(color: p.text))),
          ]),
        ),
      ],
      const SizedBox(height: 12),
      Row(children: [
        if (_recording) ...[
          Text(left > Duration.zero ? '$secs s' : 'waiting for readings…',
              key: const Key('mapping.countdown'), style: t.numberL),
          const SizedBox(width: 16),
          Text('${_rec!.polls} polls (min $_minPolls)', style: t.caption),
          const Spacer(),
          OutlinedButton(
              key: const Key('mapping.cancel'),
              onPressed: _cancel,
              child: const Text('Cancel')),
        ] else ...[
          if (!done)
            FilledButton(
              key: const Key('mapping.start'),
              onPressed: _start,
              child: Text('Start (${_duration.inSeconds} s)'),
            )
          else ...[
            OutlinedButton(
                key: const Key('mapping.redo'),
                onPressed: () {
                  _redo();
                  _start();
                },
                child: const Text('Redo')),
            const SizedBox(width: 8),
            FilledButton(
                key: const Key('mapping.next'),
                onPressed: () =>
                    setState(_current < 0 ? () => _current = 0 : _next),
                child: Text(
                    _current + 1 < _results.length ? 'Next step' : 'Report')),
          ],
          const SizedBox(width: 8),
          if (step != null && !done)
            OutlinedButton(
                key: const Key('mapping.skip'),
                onPressed: _skip,
                child: Text(step.optional ? 'Skip (optional)' : 'Skip')),
        ],
      ]),
      const SizedBox(height: 12),
      Expanded(child: _findingsView(context, result)),
    ];
    return Column(
        crossAxisAlignment: CrossAxisAlignment.start, children: children);
  }

  /// Live while recording (what is outside its rest band so far), then the
  /// step's result; for the baseline, the readings that moved at rest.
  Widget _findingsView(BuildContext context, StepResult? result) {
    final t = context.type;
    final p = context.palette;
    final b = _baseline;
    final rec = _rec;

    if (_current < 0) {
      final w = rec ?? b;
      if (w == null) return const SizedBox.shrink();
      final noisy = w.noisy;
      return _lines(
        context,
        header: rec != null
            ? 'Moving at rest so far (${noisy.length})'
            : 'Moved at rest: ${noisy.length} of ${w.readings.length} '
                'readings (their noise band is what each step is judged '
                'against)',
        lines: [
          for (final s in noisy)
            ReadingLine(
              key: Key('mapping.noise.${s.name}'),
              name: s.name,
              label: s.label,
              value: s.describe(),
              range: s.numeric
                  ? 'mean ${s.mean.toStringAsFixed(s.decimals + 1)}'
                      '${s.steadyDrift ? ' · drift' : ''}'
                  : '',
            ),
        ],
      );
    }

    if (b == null) return const SizedBox.shrink();
    List<StepFinding> findings;
    String header;
    if (rec != null) {
      WindowStats? prev;
      for (var i = _current - 1; i >= 0; i--) {
        if (_results[i].status == StepStatus.done) {
          prev = _results[i].stats;
          break;
        }
      }
      findings = rec.polls == 0 ? const [] : analyzeStep(b, rec, prev);
      header = 'Responding so far';
    } else if (result!.status == StepStatus.done) {
      findings = result.findings;
      header = result.stats!.polls == 0
          ? 'No readings arrived during this step (link dropped?)'
          : result.responders.isEmpty
              ? 'No register responded'
              : 'Responded';
    } else {
      return result.status == StepStatus.skipped
          ? Text('Skipped.', style: t.caption)
          : const SizedBox.shrink();
    }
    final ordered = [
      ...findings.where((f) => f.kind == FindingKind.changed),
      ...findings.where((f) => f.kind == FindingKind.returned),
      ...findings.where((f) => f.kind == FindingKind.carried),
    ];
    return _lines(context,
        header: header,
        headerColor: header.startsWith('No') ? p.warn : null,
        lines: [
          for (final f in ordered.take(40))
            ReadingLine(
              key: Key('mapping.finding.${f.name}'),
              name: f.name,
              label: switch (f.kind) {
                FindingKind.changed => f.label,
                FindingKind.returned => 'back to rest · ${f.label}',
                FindingKind.carried => 'held from earlier · ${f.label}',
              },
              value: f.step.describe(),
              range: switch (f.kind) {
                FindingKind.changed => 'rest ${f.baseline?.describe() ?? '—'}',
                FindingKind.returned =>
                  'back · was ${f.previous?.describe() ?? '—'}',
                FindingKind.carried =>
                  'held · rest ${f.baseline?.describe() ?? '—'}',
              },
              marked: f.kind == FindingKind.changed,
            ),
        ]);
  }

  Widget _lines(BuildContext context,
      {required String header,
      Color? headerColor,
      required List<Widget> lines}) {
    final t = context.type;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(header,
          key: const Key('mapping.findings.header'),
          style: t.caption
              .copyWith(color: headerColor, fontWeight: FontWeight.w700)),
      const SizedBox(height: 4),
      Expanded(
        child: ListView(itemExtent: ReadingLine.height, children: lines),
      ),
    ]);
  }

  Widget _reportView(BuildContext context) {
    final t = context.type;
    final p = context.palette;
    final b = _baseline;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(child: Text('Report', style: t.numberM)),
        FilledButton.icon(
          key: const Key('mapping.export'),
          onPressed: b == null ? null : _export,
          icon: const Icon(Icons.save_alt),
          label: const Text('Copy / Export'),
        ),
      ]),
      if (_savedTo != null)
        SelectableText('Saved (and copied): $_savedTo',
            key: const Key('mapping.savedTo'), style: t.caption),
      if (_exportError != null)
        Text('Export failed: $_exportError',
            style: t.caption.copyWith(color: p.fault)),
      const SizedBox(height: 8),
      Expanded(
        child: ListView(key: const Key('mapping.report'), children: [
          for (final (i, r) in _results.indexed) ...[
            Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 2),
              child: Text('${i + 1}. ${r.step.title}',
                  style: t.caption
                      .copyWith(color: p.text, fontWeight: FontWeight.w700)),
            ),
            ..._reportLines(context, r),
          ],
        ]),
      ),
    ]);
  }

  List<Widget> _reportLines(BuildContext context, StepResult r) {
    final t = context.type;
    final p = context.palette;
    Widget note(String s, [Color? c]) => Padding(
          padding: const EdgeInsets.only(left: 12),
          child: Text(s, style: t.caption.copyWith(color: c)),
        );
    switch (r.status) {
      case StepStatus.pending:
        return [note('not run')];
      case StepStatus.skipped:
        return [note('skipped')];
      case StepStatus.done:
        if (r.stats!.polls == 0) {
          return [note('no readings arrived (link dropped?)', p.warn)];
        }
        final resp = r.responders.take(5).toList();
        final ret = r.returned.take(3).toList();
        if (resp.isEmpty && ret.isEmpty) {
          return [note('no register responded', p.warn)];
        }
        return [
          for (final f in resp)
            ReadingLine(
              key: Key('mapping.report.${r.step.id}.${f.name}'),
              name: f.name,
              label: f.label,
              value: f.step.describe(),
              range: 'rest ${f.baseline?.describe() ?? '—'}',
              marked: true,
            ),
          for (final f in ret)
            ReadingLine(
              name: f.name,
              label: 'back to rest · ${f.label}',
              value: f.step.describe(),
              range: 'back · was ${f.previous?.describe() ?? '—'}',
            ),
        ];
    }
  }
}
