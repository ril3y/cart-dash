import 'dart:io';

import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import '../bus_model.dart';
import '../controller/controller_store.dart';
import '../controller/session_recorder.dart';
import '../dash_controller.dart';

/// Opens the file a recording appends to; returns its path and an appender
/// and a closer.
typedef RecordingSinkOpener = Future<RecordingSink> Function(String fileName);

class RecordingSink {
  RecordingSink(this.path, this.append, this.close);
  final String path;
  final void Function(String chunk) append;
  final void Function() close;
}

/// Default [RecordingSinkOpener]: `<external files>/recordings/<name>` on
/// Android (`/sdcard/Android/data/<package>/files/recordings`, reachable by
/// `adb pull`), else the documents dir. Each chunk is appended
/// synchronously, so a crash loses at most the poll being written.
Future<RecordingSink> openRecordingFile(String fileName) async {
  Directory? base;
  if (Platform.isAndroid) {
    try {
      base = await getExternalStorageDirectory();
    } on Object {
      base = null;
    }
  }
  base ??= await getApplicationDocumentsDirectory();
  final dir = Directory('${base.path}/recordings');
  await dir.create(recursive: true);
  final f = File('${dir.path}/$fileName');
  final raf = f.openSync(mode: FileMode.append);
  return RecordingSink(f.path, raf.writeStringSync, raf.closeSync);
}

/// Record every live reading of every poll to CSV, with marker buttons the
/// owner taps while doing things to the cart. Polls through the shared
/// [ControllerStore] in fast mode while open; read-only.
class RecorderPage extends StatefulWidget {
  const RecorderPage({
    super.key,
    required this.onClose,
    this.opener = openRecordingFile,
  });

  final VoidCallback onClose;
  final RecordingSinkOpener opener;

  @override
  State<RecorderPage> createState() => _RecorderPageState();
}

class _RecorderPageState extends State<RecorderPage> {
  ControllerStore? _store;
  ControllerReadout? _seen;
  SessionRecorder? _rec;
  RecordingSink? _sink;
  String? _lastPath;
  String? _error;
  bool _opening = false;
  final List<String> _recentMarkers = [];
  int _freeMarks = 0;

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
      _seen = s.lastRead;
    }
  }

  @override
  void dispose() {
    _stop(notify: false);
    _store?.unwatchLive(fast: true);
    _store?.removeListener(_onStore);
    super.dispose();
  }

  void _onStore() {
    final s = _store;
    final r = s?.lastRead;
    if (s == null || r == null || identical(r, _seen)) return;
    _seen = r;
    final rec = _rec;
    if (rec == null) return;
    final bus = context.bus;
    try {
      rec.poll(r,
          full: s.lastReadFull,
          took: s.lastReadFull ? s.lastLiveReadTime : s.lastPartialReadTime,
          faultCodes: bus.list(Keys.faultCodes),
          alarmCodes: bus.list(Keys.alarmCodes));
    } on Object catch (e) {
      _error = 'Write failed: $e';
      _stop();
    }
    if (mounted) setState(() {});
  }

  Future<void> _start() async {
    if (_rec != null || _opening) return;
    setState(() => _opening = true);
    final now = context.dash.now();
    final store = _store;
    final info = store?.info;
    try {
      final sink = await widget.opener(recordingFileName(now));
      if (!mounted) {
        sink.close();
        return;
      }
      setState(() {
        _sink = sink;
        _lastPath = sink.path;
        _error = null;
        _recentMarkers.clear();
        _freeMarks = 0;
        _rec = SessionRecorder(
          append: sink.append,
          startedAt: now,
          table: info?.table ?? store?.live?.table,
          firmware: info == null
              ? null
              : 'fw ${info.fwId}/${info.fwVer} sw ${info.swId}/${info.swVer}'
                  ' mot ${info.motId}/${info.motType}',
          pollNote: 'fast: back-to-back, '
              '${ControllerStore.fastPeriod.inMilliseconds} ms floor; '
              'partial polls read groups '
              '${ControllerStore.fastGroups.join('|')}, every '
              '${ControllerStore.fullEvery}th poll reads all',
        );
      });
      debugPrint('recorder: recording to ${sink.path}');
    } on Object catch (e) {
      setState(() => _error = 'Could not open the file: $e');
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  void _stop({bool notify = true}) {
    final rec = _rec, sink = _sink;
    if (rec == null || sink == null) return;
    try {
      sink.close();
    } on Object {
      // Closing a file that failed to write: nothing more to save.
    }
    debugPrint('recorder: stopped, ${rec.polls} polls, ${rec.rows} rows, '
        '${rec.markers} markers -> ${sink.path}');
    _rec = null;
    _sink = null;
    if (notify && mounted) setState(() {});
  }

  void _mark(String label) {
    final rec = _rec;
    if (rec == null) return;
    try {
      rec.marker(label, context.dash.now());
    } on Object catch (e) {
      _error = 'Write failed: $e';
      _stop();
    }
    setState(() {
      _recentMarkers.insert(0, label);
      if (_recentMarkers.length > 3) _recentMarkers.removeLast();
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final p = context.palette;
    final bus = context.bus;
    final link = bus.text(Keys.ctrlLink);
    final connected = link == 'connected';
    final rec = _rec;
    final store = _store;
    final rate = store?.pollRate;
    final full = store?.lastLiveReadTime?.inMilliseconds;
    final part = store?.lastPartialReadTime?.inMilliseconds;
    final alarms = bus.list(Keys.alarmCodes);
    final faults = bus.list(Keys.faultCodes);

    // One scrolling column, markers straight under Record: on the head unit
    // the pane is ~512 px wide and short, and a grid in an Expanded below
    // the path and fault lines was squeezed out of sight.
    return SingleChildScrollView(
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(
          child: Text(
            connected
                ? 'Every reading of every poll to CSV · read-only'
                    '${rate == null ? '' : ' · ${rate.toStringAsFixed(1)} polls/s'}'
                    '${full == null ? '' : ' · full $full ms'}'
                    '${part == null ? '' : ' · partial $part ms'}'
                : 'Controller link: ${link ?? 'off'} — waiting for it',
            key: const Key('recorder.status'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: t.caption.copyWith(color: connected ? null : p.warn),
          ),
        ),
        IconButton(
          key: const Key('recorder.close'),
          tooltip: 'Close',
          onPressed: widget.onClose,
          icon: const Icon(Icons.close),
        ),
      ]),
      const SizedBox(height: 8),
      Row(children: [
        if (rec == null)
          FilledButton.icon(
            key: const Key('recorder.record'),
            onPressed: _opening ? null : _start,
            icon: const Icon(Icons.fiber_manual_record),
            label: const Text('Record'),
          )
        else
          FilledButton.icon(
            key: const Key('recorder.stop'),
            style: FilledButton.styleFrom(backgroundColor: p.fault),
            onPressed: _stop,
            icon: const Icon(Icons.stop),
            label: const Text('Stop'),
          ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            rec != null
                ? '${rec.polls} polls · ${rec.rows} rows · '
                    '${rec.markers} markers'
                : (_lastPath == null ? 'Not recording' : 'Stopped'),
            key: const Key('recorder.counts'),
            style: t.small.copyWith(color: p.text),
          ),
        ),
      ]),
      const SizedBox(height: 12),
      LayoutBuilder(builder: (context, box) {
        const gap = 8.0;
        final cols = box.maxWidth < 360 ? 2 : 3;
        final w = ((box.maxWidth - gap * (cols - 1)) / cols).floorToDouble();
        return Wrap(
          key: const Key('recorder.markers'),
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final m in kRecorderMarkers)
              SizedBox(
                  width: w, height: 56, child: _markerButton(context, m, m)),
            SizedBox(
                width: w,
                height: 56,
                child: _markerButton(context, 'Mark', null)),
          ],
        );
      }),
      if (_recentMarkers.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text('Marked: ${_recentMarkers.join(' · ')}',
              key: const Key('recorder.recent'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.caption.copyWith(color: p.text)),
        ),
      if (_lastPath != null) ...[
        const SizedBox(height: 8),
        SelectableText(_lastPath!,
            key: const Key('recorder.path'), style: t.caption),
      ],
      if (_error != null)
        Text(_error!, style: t.caption.copyWith(color: p.fault)),
      const SizedBox(height: 4),
      Text(
          'Active faults: ${faults.isEmpty ? '—' : faults.join(', ')} · '
          'alarms: ${alarms.isEmpty ? '—' : alarms.join(', ')}',
          key: const Key('recorder.faults'),
          style: t.caption),
    ]));
  }

  Widget _markerButton(BuildContext context, String title, String? label) {
    final enabled = _rec != null;
    return FilledButton.tonal(
      key: Key('recorder.marker.$title'),
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      onPressed: enabled ? () => _mark(label ?? 'Mark ${++_freeMarks}') : null,
      child: Text(title,
          textAlign: TextAlign.center,
          maxLines: 2,
          style: context.type.small.copyWith(fontWeight: FontWeight.w700)),
    );
  }
}
