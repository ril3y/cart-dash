import 'dart:io';

import 'package:cart_core/cart_core.dart' show RelayDiag;
import 'package:flutter/foundation.dart';

/// [RelayDiag] into `relay_diag.log` under app support, so "why did the
/// relay box go offline" survives a restart and the head unit's flooded
/// logcat. Kept under [maxBytes]: the older half moves to
/// `relay_diag.log.1`. Each line is also printed (tag `relay:`).
class RelayDiagFile {
  RelayDiagFile(String dir, {this.maxBytes = 512 * 1024})
      : file = File('$dir/relay_diag.log');

  final File file;
  final int maxBytes;

  /// Points [RelayDiag] here and notes the start.
  static RelayDiagFile attach(String dir) {
    final f = RelayDiagFile(dir);
    RelayDiag.sink = f.write;
    RelayDiag.log('app started');
    return f;
  }

  void write(String line) {
    debugPrint('relay: $line');
    try {
      if (file.existsSync() && file.lengthSync() > maxBytes) {
        file.renameSync('${file.path}.1');
      }
      file.writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
    } on Object catch (e) {
      debugPrint('relay: diagnostics file unwritable: $e');
    }
  }
}
