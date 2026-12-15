import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../dash_controller.dart';
import 'launch_capture_file.dart';
import 'pedal_test.dart';

/// Controller › Test: the parked pedal test's guide, with live feedback.
/// Only in a build with the probe test gate (kProbeTest).
///
/// It observes only: the live feed is the launch capture's records (one per
/// poll cycle: about 10 a second when the link keeps up, not guaranteed).
/// The capture file is the run's evidence, written in batches about once a
/// second, so a reading on screen is not proof it was saved. And
/// the tune shown is the drive-mode service's last state (no refresh is
/// triggered, so the probe command's arming is not disturbed). There are
/// no write buttons: the probe and its restore stay on the reviewed
/// one-shot command path.
///
/// Fail closed: no readings for a second, a different capture file or
/// controller session, or a change of the service's state stops the run;
/// it never resumes. The page ends the capture on close only if it started
/// it.
class PedalTestPage extends StatefulWidget {
  const PedalTestPage(
      {super.key,
      this.capture,
      this.config,
      this.clock,
      this.monotonic,
      this.modes});

  /// Defaults to the app's [LaunchCaptureFile] (LaunchCapture.sink).
  final LaunchCaptureFile? capture;
  final PedalTestConfig? config;
  final DateTime Function()? clock;

  /// Monotonic time for the freshness watchdog (default: a stopwatch), so
  /// a wall-clock change can't keep old readings live.
  final Duration Function()? monotonic;

  /// Defaults to [DriveModeScope] (tests pass one).
  final DriveModeService? modes;

  @override
  State<PedalTestPage> createState() => _PedalTestPageState();
}

class _PedalTestPageState extends State<PedalTestPage> {
  LaunchCaptureFile? _capture;
  StreamSubscription<Map<String, Object?>>? _recSub;
  StreamSubscription<DriveModeState>? _modeSub;
  DriveModeState? _mode;
  PedalSample? _last;
  Duration? _lastAt;
  final _sw = Stopwatch()..start();
  PedalTestRun? _run;
  String? _runLabel;

  /// What the run is bound to: its capture file, controller session and
  /// the service state it started under.
  String? _runCapture, _runSession;
  DriveModeState? _runMode;

  /// The capture this page asked for: requested (not yet begun), then its
  /// file name once it begins. The page ends only that capture.
  bool _requested = false;
  String? _ownedCapture;
  DriveModeService? _svc;
  List<PedalRunResult> _results = [];
  Timer? _tick;

  File? get _store =>
      _capture == null ? null : File('${_capture!.dir}/pedal_test_runs.json');

  @override
  void initState() {
    super.initState();
    final sink = LaunchCapture.sink;
    _capture = widget.capture ?? (sink is LaunchCaptureFile ? sink : null);
    _recSub = _capture?.records.listen(_onRecord);
    _results = _load();
    _goLive();
    _tick = Timer.periodic(const Duration(milliseconds: 250), (_) {
      // Readings lost mid-run: the run stops (it never keeps prompting
      // on old data).
      if (!_freshFor(const Duration(seconds: 1))) {
        _stopRun('live readings lost');
      }
      if (mounted) setState(() {});
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final svc = widget.modes ?? DriveModeScope.of(context);
    if (identical(svc, _svc) && _modeSub != null) return;
    _svc = svc;
    unawaited(_modeSub?.cancel());
    _mode = svc?.state;
    _modeSub = svc?.changes.listen((s) {
      if (!identical(s, _runMode)) _stopRun('the controller state changed');
      if (mounted) setState(() => _mode = s);
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    unawaited(_recSub?.cancel());
    unawaited(_modeSub?.cancel());
    if (_ownedCapture != null && _captureName == _ownedCapture) {
      _capture?.requestStop();
    }
    super.dispose();
  }

  void _goLive() {
    if (_capture != null && _capture!.current == null) {
      _capture!.request();
      _requested = true;
    }
  }

  String? get _captureName => _capture?.current?.path.split('/').last;

  void _stopRun(String why) {
    final run = _run;
    if (run == null || run.status != PedalRunStatus.running) return;
    run.stop(why);
    _finish();
  }

  bool get _live => _freshFor(const Duration(seconds: 1));

  bool _freshFor(Duration d) => _lastAt != null && _mono() - _lastAt! < d;

  Duration _mono() => (widget.monotonic ?? () => _sw.elapsed)();

  DateTime _now() => (widget.clock ?? DateTime.now)();

  /// Safe to start: fresh readings, every safety reading as required, a
  /// capture running and a controller session.
  bool get _ready {
    final s = _live ? _last : null;
    return s != null &&
        s.safe &&
        _captureName != null &&
        _svc?.sessionToken != null;
  }

  void _onRecord(Map<String, Object?> r) {
    final s = PedalSample.fromRecord(r,
        maxAgeMs:
            (widget.config ?? const PedalTestConfig()).maxAge.inMilliseconds);
    if (s == null) return;
    if (_requested && _captureName != null) {
      _ownedCapture = _captureName; // the capture this page's request began
      _requested = false;
    }
    if (!s.delivered) {
      // A late record: it neither shows nor counts as live; a running run
      // sees its readings as missing and stops.
      final run = _run;
      if (run != null && run.status == PedalRunStatus.running) {
        run.add(s);
        if (run.status != PedalRunStatus.running) _finish();
      }
      if (mounted) setState(() {});
      return;
    }
    _last = s;
    _lastAt = _mono();
    final run = _run;
    if (run != null && run.status == PedalRunStatus.running) {
      if (_captureName != _runCapture) {
        _stopRun('the recording changed');
      } else if (_svc?.sessionToken != _runSession) {
        _stopRun('the controller connection changed');
      } else {
        run.add(s);
        if (run.status != PedalRunStatus.running) _finish();
      }
    }
    if (mounted) setState(() {});
  }

  String get _tuneLabel => switch (_mode) {
        DriveModeProbe() => 'Probe (36 %)',
        DriveModeVerified(:final mode) => mode == DriveMode.standard
            ? 'Standard (35 %)'
            : mode.name[0].toUpperCase() + mode.name.substring(1),
        DriveModeUnavailable(:final mode) =>
          mode == null ? 'unknown' : '${mode.name} (writes unavailable)',
        DriveModeUnknownTune() => 'unknown tune',
        DriveModeMixed() => 'MIXED',
        DriveModeApplying(:final label) => 'changing to $label',
        null => 'not read',
      };

  void _start() {
    if (!_ready) return;
    setState(() {
      _run = PedalTestRun(config: widget.config ?? const PedalTestConfig());
      _runLabel = _tuneLabel;
      _runCapture = _captureName;
      _runSession = _svc?.sessionToken;
      _runMode = _mode;
    });
  }

  void _cancel() => _stopRun('cancelled');

  void _finish() {
    final run = _run;
    if (run == null) return;
    final result = PedalRunResult(
      label: _runLabel ?? _tuneLabel,
      at: _now(),
      targets: run.stats(),
      complete: run.status == PedalRunStatus.done,
      capture: _runCapture,
      session: _runSession,
      stopReason: run.stopReason,
    );
    if (run.holds.isNotEmpty) {
      _results = [..._results, result];
      _save();
    }
    if (mounted) setState(() {});
  }

  List<PedalRunResult> _load() {
    try {
      final f = _store;
      if (f == null || !f.existsSync()) return [];
      final j = jsonDecode(f.readAsStringSync());
      final runs = j is Map ? j['runs'] : null;
      if (runs is! List) return [];
      return runs
          .map(PedalRunResult.fromJson)
          .whereType<PedalRunResult>()
          .toList();
    } on Object {
      return [];
    }
  }

  void _save() {
    try {
      _store?.writeAsStringSync(jsonEncode({
        'version': 1,
        'runs': [for (final r in _results) r.toJson()],
      }));
    } on Object {
      // The capture files remain the evidence.
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final run = _run;
    // Nothing shown from old readings.
    final s = _live ? _last : null;
    if (_capture == null) {
      return Center(
          child: Text('No place to record (app support unavailable).',
              style: t.body));
    }
    return ListView(padding: const EdgeInsets.only(bottom: 24), children: [
      Wrap(spacing: 8, runSpacing: 8, children: [
        _Chip('Tune: $_tuneLabel', _mode is DriveModeProbe ? p.warn : p.accent),
        _Chip(_live ? 'Live' : 'No live data', _live ? p.charge : p.fault),
        _Chip(
            s == null || s.forward == null || s.reverse == null
                ? 'Direction ?'
                : s.neutral
                    ? 'Neutral'
                    : 'NOT NEUTRAL',
            s?.neutral ?? false ? p.charge : p.fault),
        _Chip('Motor ${s?.motorRpm?.toStringAsFixed(0) ?? '?'} rpm',
            s?.motorRpm == 0 ? p.charge : p.fault),
        _Chip(
            switch (s?.parkBrake) {
              true => 'Park brake on',
              false => 'PARK BRAKE OFF',
              null => 'Park brake ?',
            },
            (s?.parkBrake ?? false) ? p.charge : p.fault),
        _Chip(
            switch (s?.activeFault) {
              0 => 'No fault',
              null => 'Fault ?',
              final f => 'FAULT $f',
            },
            s?.activeFault == 0 ? p.charge : p.fault),
      ]),
      const SizedBox(height: 16),
      Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        _Big('Pedal', s?.signal == null ? '—' : s!.signal!.toStringAsFixed(2),
            'V'),
        const SizedBox(width: 32),
        _Big('Opening',
            s?.opening == null ? '—' : s!.opening!.toStringAsFixed(0), '%'),
        const SizedBox(width: 32),
        if (run != null && run.status == PedalRunStatus.running)
          _Big('Steady', run.steady ? 'yes' : 'no', ''),
      ]),
      const SizedBox(height: 12),
      SizedBox(
        height: 48,
        child: CustomPaint(
          painter: _GaugePainter(
            value: s?.signal,
            target: run?.step?.target,
            band: run?.config.band ?? 0.05,
            ok: run != null && run.steady && run.inBand,
            p: p,
          ),
        ),
      ),
      const SizedBox(height: 16),
      _instruction(context, run),
      const SizedBox(height: 12),
      Row(children: [
        if (run == null || run.status != PedalRunStatus.running)
          FilledButton(
              key: const Key('pedal.start'),
              onPressed: _live ? (_ready ? _start : null) : _goLive,
              child: Text(_live
                  ? (_ready
                      ? 'Start run'
                      : 'Waiting: ${s?.unsafeReason ?? 'recording'}')
                  : 'Start live readings'))
        else
          OutlinedButton(
              key: const Key('pedal.cancel'),
              onPressed: _cancel,
              child: const Text('Cancel run')),
      ]),
      const SizedBox(height: 24),
      ..._resultsView(context),
    ]);
  }

  Widget _instruction(BuildContext context, PedalTestRun? run) {
    final t = context.type;
    final p = context.palette;
    if (run == null) {
      return Text(
          'Cart in neutral, park brake on, wheels chocked. Start a run, then '
          'follow the prompts: hold the pedal steady at each voltage until '
          'the bar fills.',
          style: t.body);
    }
    switch (run.status) {
      case PedalRunStatus.done:
        return Text('Run complete. Foot off.',
            style: t.title.copyWith(color: p.charge));
      case PedalRunStatus.stopped:
        return Text('Run stopped: ${run.stopReason}. Foot off.',
            style: t.title.copyWith(color: p.fault));
      case PedalRunStatus.running:
        final st = run.step!;
        final frac = (run.progress.inMilliseconds / run.needed.inMilliseconds)
            .clamp(0.0, 1.0);
        final what = st.isHold
            ? 'Hold at ${st.target!.toStringAsFixed(2)} V (${st.name})'
            : 'Foot off';
        final sig = run.last?.signal;
        final hint = !st.isHold || sig == null
            ? 'take your foot fully off'
            : (run.inBand
                ? (run.steady ? 'steady: keep holding' : 'keep it still')
                : sig < st.target!
                    ? 'press a little more'
                    : 'ease off a little');
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
              'Step ${run.stepIndex + 1} of ${run.steps.length} · '
              'round ${st.rep} of ${run.config.reps}',
              style: t.small),
          Text(what, style: t.title),
          Text(hint, style: t.body.copyWith(color: p.textDim)),
          const SizedBox(height: 8),
          LinearProgressIndicator(value: frac, minHeight: 10),
        ]);
    }
  }

  List<Widget> _resultsView(BuildContext context) {
    final t = context.type;
    if (_results.isEmpty) return [];
    final cfg = widget.config ?? const PedalTestConfig();
    final out = <Widget>[
      Text('Runs', style: t.title),
      for (final r in _results.reversed.take(6))
        Text(
            '${r.label} · ${_hm(r.at)} · '
            '${r.targets.values.fold<int>(0, (a, b) => a + b.holds)} holds'
            '${r.complete ? '' : ' (stopped: ${r.stopReason}; not compared)'}',
            style: t.small),
    ];
    // Completed runs only, oldest first, the last three.
    final done = _results.where((r) => r.complete).toList();
    final cols = done.length > 3 ? done.sublist(done.length - 3) : done;
    if (cols.length >= 2) {
      final targets = {for (final r in cols) ...r.targets.keys}.toList()
        ..sort();
      out.addAll([
        const SizedBox(height: 12),
        Text('Opening at each hold (mean pedal voltage in brackets)',
            style: t.body),
        Table(
          defaultColumnWidth: const IntrinsicColumnWidth(),
          children: [
            _row(t, ['Target', for (final r in cols) r.label], header: true),
            for (final k in targets)
              _row(t, [
                '${k.toStringAsFixed(2)} V',
                for (final r in cols)
                  r.targets[k] == null
                      ? '—'
                      : '${r.targets[k]!.meanOpening.toStringAsFixed(1)} % '
                          '(${r.targets[k]!.meanSignal.toStringAsFixed(3)} V)',
              ]),
          ],
        ),
        Text(
            'Openings are comparable only where the pedal voltages match '
            'within ${cfg.matchVolts.toStringAsFixed(2)} V; elsewhere the '
            'difference may just be pedal position. Claude does the full '
            'analysis from the recordings.',
            style: t.small),
      ]);
    }
    return out;
  }

  static String _hm(DateTime d) =>
      '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

  static TableRow _row(CartType t, List<String> cells, {bool header = false}) =>
      TableRow(children: [
        for (final c in cells)
          Padding(
            padding: const EdgeInsets.only(right: 24, bottom: 4),
            child: Text(c, style: header ? t.caption : t.body),
          ),
      ]);
}

class _Chip extends StatelessWidget {
  const _Chip(this.text, this.color);
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
            border: Border.all(color: color, width: 2),
            borderRadius: BorderRadius.circular(20)),
        child: Text(text,
            style: context.type.small
                .copyWith(color: color, fontWeight: FontWeight.w700)),
      );
}

class _Big extends StatelessWidget {
  const _Big(this.label, this.value, this.unit);
  final String label, value, unit;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: t.caption),
      Text.rich(TextSpan(children: [
        TextSpan(text: value, style: t.numberXL),
        TextSpan(text: ' $unit', style: t.unit),
      ])),
    ]);
  }
}

/// Pedal voltage 0–3.5 V, the target band, and the needle.
class _GaugePainter extends CustomPainter {
  _GaugePainter(
      {required this.value,
      required this.target,
      required this.band,
      required this.ok,
      required this.p});
  final double? value, target;
  final double band;
  final bool ok;
  final CartPalette p;
  static const max = 3.5;

  @override
  void paint(Canvas canvas, Size size) {
    double x(double v) => (v / max).clamp(0.0, 1.0) * size.width;
    final track = RRect.fromRectAndRadius(
        Rect.fromLTWH(0, size.height * 0.3, size.width, size.height * 0.4),
        const Radius.circular(8));
    canvas.drawRRect(track, Paint()..color = p.surfaceHigh);
    final tg = target;
    if (tg != null) {
      canvas.drawRect(Rect.fromLTRB(x(tg - band), 0, x(tg + band), size.height),
          Paint()..color = (ok ? p.charge : p.accent).withValues(alpha: 0.35));
    }
    final v = value;
    if (v != null) {
      canvas.drawRect(
          Rect.fromLTWH(x(v) - 2, 0, 4, size.height), Paint()..color = p.text);
    }
  }

  @override
  bool shouldRepaint(_GaugePainter old) =>
      old.value != value || old.target != target || old.ok != ok || old.p != p;
}
