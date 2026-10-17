import 'dart:typed_data';

import 'framing.dart';

/// Direction of a captured chunk.
enum CaptureDirection { tx, rx }

/// One line of a `.hex` capture: `<unix-seconds> tx|rx <hex bytes>`
/// (format written by bintelli-excar `hexlog_writer` and the TCP bridge).
class CaptureLine {
  const CaptureLine(this.time, this.direction, this.bytes);
  final double time;
  final CaptureDirection direction;
  final Uint8List bytes;

  String format() =>
      '${time.toStringAsFixed(6)} ${direction.name} ${hexBytes(bytes)}';
}

/// Parses a whole `.hex` capture. Blank lines and `#` comments are skipped.
List<CaptureLine> parseHexCapture(String text) {
  final out = <CaptureLine>[];
  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    final parts = line.split(RegExp(r'\s+'));
    if (parts.length < 3) {
      throw FormatException('bad capture line', line);
    }
    final dir = switch (parts[1]) {
      'tx' => CaptureDirection.tx,
      'rx' => CaptureDirection.rx,
      _ => throw FormatException('bad direction', line),
    };
    out.add(CaptureLine(
        double.parse(parts[0]), dir, parseHex(parts.sublist(2).join())));
  }
  return out;
}
