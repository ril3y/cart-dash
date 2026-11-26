import 'dart:convert';
import 'dart:io';

import 'package:cart_core/cart_core.dart'
    show TuningBaseline, TuningBaselineStore;
import 'package:flutter/foundation.dart';

/// The drive-mode baseline and the "Cart Dash has written to this
/// controller" mark, in `tuning_baseline.json` under app support.
///
/// - Every change is written to a temporary file and renamed into place;
///   the in-memory state changes only after that succeeded.
/// - Any problem (unreadable or unexpected file, a failed write) becomes a
///   [fault] that blocks every controller write until the file is repaired.
/// - A missing file reads as "never written" (the constructor cannot tell a
///   new unit from a deleted file). What stops a changed tune from being
///   commissioned then is the service's rule: only a vector equal to the
///   pinned reference tune can become the baseline.
class TuningBaselineFile implements TuningBaselineStore {
  TuningBaselineFile(String dir)
      : file = File('$dir/tuning_baseline.json'),
        _tmp = File('$dir/tuning_baseline.json.tmp') {
    try {
      if (!file.existsSync()) return;
      final j = jsonDecode(file.readAsStringSync());
      if (j is! Map<String, Object?> ||
          j['version'] != 1 ||
          j['everWritten'] is! bool ||
          !j.containsKey('baseline')) {
        throw const FormatException('unexpected content');
      }
      final b = j['baseline'];
      _baseline = b == null
          ? null
          : TuningBaseline.fromJson((b as Map).cast<String, Object?>());
      _everWritten = j['everWritten']! as bool;
    } on Object catch (e) {
      fault = 'unreadable ${file.path} ($e)';
      debugPrint('drive modes: $fault');
    }
  }

  final File file;
  final File _tmp;
  TuningBaseline? _baseline;
  bool _everWritten = false;

  @override
  String? fault;

  @override
  bool get durable => true;

  @override
  bool get everWritten => _everWritten || fault != null;

  @override
  TuningBaseline? load() => fault == null ? _baseline : null;

  @override
  void record(TuningBaseline b) {
    _persist(b, _everWritten);
    _baseline = b;
  }

  @override
  void markWritten() {
    if (_everWritten && fault == null) return;
    _persist(_baseline, true);
    _everWritten = true;
  }

  /// Writes the candidate state atomically, or records a fault and throws.
  void _persist(TuningBaseline? b, bool written) {
    final f = fault;
    if (f != null) throw StateError('baseline storage fault: $f');
    try {
      _tmp.writeAsStringSync(
          jsonEncode({
            'version': 1,
            'everWritten': written,
            'baseline': b?.toJson(),
          }),
          flush: true);
      _tmp.renameSync(file.path);
    } on Object catch (e) {
      fault = 'could not write ${file.path} ($e)';
      debugPrint('drive modes: $fault');
      rethrow;
    }
  }
}
