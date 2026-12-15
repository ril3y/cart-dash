import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cart_core/cart_core.dart' show LaunchCapture, LaunchCaptureSink;
import 'package:flutter/foundation.dart';

/// [LaunchCapture] into files under app support, requested over adb (there
/// is no switch in the UI). Read-only: a capture only adds reads to the
/// controller poll.
///
/// - `touch launch_capture.on` asks for one capture. The flag is consumed
///   (deleted) when the capture begins, so one request gives one capture, and
///   an app restart neither restarts nor overwrites it. If the flag can't be
///   deleted, no capture begins.
/// - Each capture is its own file,
///   `launch_capture-<yyyyMMdd-HHmmss>-<random>.jsonl`, created exclusively
///   (never truncating an existing file, whatever the clock says):
///   a `{"header": ...}` line, one line per poll cycle (format in
///   [LaunchCapture.recordOf]), and an `{"end": reason, "summary": ...}`
///   line. The newest [keepFiles] are kept; the running one never goes.
/// - It ends after [maxDuration] (monotonic), at [maxBytes], when
///   `launch_capture.stop` appears (checked at each batch write; consumed),
///   or when the controller link ends.
/// - Records are written in batches about once a second ([flushEvery]
///   records): a sudden power loss can lose the last batch.
class LaunchCaptureFile implements LaunchCaptureSink {
  LaunchCaptureFile(
    this.dir, {
    this.maxDuration = const Duration(minutes: 15),
    this.maxBytes = 8 * 1024 * 1024,
    this.flushEvery = 10,
    this.keepFiles = 5,
    DateTime Function()? clock,
    Duration Function()? monotonic,
    Random? random,
  })  : flag = File('$dir/launch_capture.on'),
        stopFlag = File('$dir/launch_capture.stop'),
        _now = clock ?? DateTime.now,
        _mono = monotonic ?? _stopwatch(),
        _random = random ?? Random();

  final String dir;
  final File flag;
  final File stopFlag;
  final Duration maxDuration;
  final int maxBytes;
  final int flushEvery;
  final int keepFiles;
  final DateTime Function() _now;
  final Duration Function() _mono;
  final Random _random;

  static Duration Function() _stopwatch() {
    final sw = Stopwatch()..start();
    return () => sw.elapsed;
  }

  /// The running capture's file (null: none).
  File? current;

  /// Every record of a running capture, as it is taken (the pedal test
  /// panel's live feed). Read only, like the capture itself.
  Stream<Map<String, Object?>> get records => _records.stream;
  final _records = StreamController<Map<String, Object?>>.broadcast();

  /// Asks for a capture, as `touch launch_capture.on` does.
  void request() {
    try {
      flag.writeAsStringSync('');
    } on Object catch (e) {
      debugPrint('launch capture: could not request ($e)');
    }
  }

  /// Asks the running capture to end, as `touch launch_capture.stop` does.
  void requestStop() {
    try {
      stopFlag.writeAsStringSync('');
    } on Object catch (e) {
      debugPrint('launch capture: could not request a stop ($e)');
    }
  }

  Duration? _startedAt;

  @override
  String? stopReason;
  int _bytes = 0;
  final _pending = StringBuffer();
  int _pendingRecords = 0;
  bool _broken = false;

  /// Hooks [LaunchCapture] to this directory.
  static LaunchCaptureFile attach(String dir) {
    final f = LaunchCaptureFile(dir);
    LaunchCapture.sink = f;
    return f;
  }

  @override
  bool get requested {
    try {
      return flag.existsSync();
    } on Object {
      return false;
    }
  }

  @override
  bool begin(Map<String, Object?> header) {
    if (current != null) return false;
    try {
      flag.deleteSync(); // consume the request first
      if (stopFlag.existsSync()) stopFlag.deleteSync(); // a stale stop
      final file = _create(_now());
      final line = '${jsonEncode({'header': header})}\n';
      file.writeAsStringSync(line, mode: FileMode.append, flush: true);
      current = file;
      _startedAt = _mono();
      stopReason = null;
      _bytes = line.length;
      _pending.clear();
      _pendingRecords = 0;
      _broken = false;
      debugPrint('launch capture: started ${file.path}');
      _prune();
      return true;
    } on Object catch (e) {
      debugPrint('launch capture: not started: $e');
      return false;
    }
  }

  @override
  bool record(Map<String, Object?> record) {
    if (current == null || _broken) {
      stopReason = 'file unwritable';
      return false;
    }
    _records.add(record);
    final line = '${jsonEncode(record)}\n';
    _pending.write(line);
    _pendingRecords++;
    _bytes += line.length;
    if (_pendingRecords >= flushEvery) {
      _flush();
      if (_stopAsked()) {
        stopReason = 'stop requested';
        return false;
      }
    }
    if (_broken) {
      stopReason = 'file unwritable';
      return false;
    }
    if (_bytes >= maxBytes) {
      stopReason = 'size limit';
      return false;
    }
    if (_mono() - _startedAt! >= maxDuration) {
      stopReason = 'time limit';
      return false;
    }
    return true;
  }

  @override
  void end(String reason, Map<String, Object?> summary) {
    if (current == null) return;
    _pending.write('${jsonEncode({
          'end': reason,
          'summary': {...summary, 'bytes': _bytes},
        })}\n');
    _flush();
    debugPrint('launch capture: ended ($reason) after $_bytes bytes');
    current = null;
    _startedAt = null;
  }

  void _flush() {
    final file = current;
    if (file == null || _pending.isEmpty) return;
    try {
      file.writeAsStringSync(_pending.toString(),
          mode: FileMode.append, flush: true);
    } on Object catch (e) {
      debugPrint('launch capture: file unwritable: $e');
      _broken = true;
    }
    _pending.clear();
    _pendingRecords = 0;
  }

  bool _stopAsked() {
    try {
      if (!stopFlag.existsSync()) return false;
      stopFlag.deleteSync();
      return true;
    } on Object {
      return false;
    }
  }

  /// A new, empty capture file: an exclusive create, so an existing file
  /// (same second, or a clock that went back) is never reused.
  File _create(DateTime now) {
    for (var i = 0;; i++) {
      final id = _random.nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
      final f = File('$dir/launch_capture-${_stamp(now)}-$id.jsonl');
      try {
        f.createSync(exclusive: true);
        return f;
      } on FileSystemException {
        if (i >= 20) rethrow;
      }
    }
  }

  void _prune() {
    try {
      final active = current?.path;
      final files = Directory(dir)
          .listSync()
          .whereType<File>()
          .where((f) =>
              f.path != active &&
              RegExp(r'launch_capture-\d{8}-\d{6}-[0-9a-f]{8}\.jsonl$')
                  .hasMatch(f.path))
          .toList()
        ..sort((a, b) => b.path.compareTo(a.path));
      // The running capture always stays; keep the newest others with it.
      for (final f in files.skip(keepFiles - 1)) {
        f.deleteSync();
      }
    } on Object {
      // Old captures left behind: harmless.
    }
  }

  static String _stamp(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.year}${two(t.month)}${two(t.day)}-'
        '${two(t.hour)}${two(t.minute)}${two(t.second)}';
  }
}
