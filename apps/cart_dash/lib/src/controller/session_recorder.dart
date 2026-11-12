import 'package:cart_core/cart_core.dart';

/// Session recorder: every reading of every live poll, active fault/alarm
/// codes and owner markers, as one long-format CSV.
///
/// Plain Dart: output goes through [append] (the page appends each chunk to
/// a file), so the format is testable without IO. Read-only: it only writes
/// what the shared live poll already read.
///
/// Format (RFC 4180 quoting):
///
/// ```
/// # Cart Dash controller recording
/// # started=2026-10-26T14:00:00.000, table=TFW-P0301, firmware=...
/// # poll=fast: back-to-back, 250 ms floor; partial polls re-read only ...
/// t_ms,poll,kind,name,raw,value,text
/// 0,1,poll,full,,912,
/// 0,1,v,BrakeAI1,54,54,54
/// 0,1,v,BrakeDI,1,,On
/// 0,1,faults,fault_codes,,,
/// 0,1,faults,alarm_codes,,,40
/// 1234,1,marker,Pedal down,,,Pedal down
/// ```
///
/// * `t_ms`: milliseconds since the recording started (poll rows use the
///   readout's read time; markers the tap time).
/// * `poll`: poll number (markers carry the number of the last poll).
/// * `kind`: `poll` (one per poll: `name` full|partial, `value` the read time
///   in ms), `v` (one reading: raw register, scaled value or empty for
///   enums/digital, display text), `faults` (`fault_codes` / `alarm_codes`,
///   `;`-separated in `text`), `marker` (label in `name` and `text`).
class SessionRecorder {
  SessionRecorder({
    required this.append,
    required this.startedAt,
    this.table,
    this.firmware,
    this.pollNote,
  }) {
    append([
      '# Cart Dash controller recording',
      // ignore: no_adjacent_strings_in_list -- one line, split for width.
      '# started=${startedAt.toIso8601String()}, table=${table ?? 'unknown'}'
          ', firmware=${firmware ?? 'unknown'}',
      if (pollNote != null) '# poll=$pollNote',
      header,
    ].map((l) => '$l\n').join());
  }

  static const header = 't_ms,poll,kind,name,raw,value,text';

  final void Function(String chunk) append;
  final DateTime startedAt;
  final String? table;
  final String? firmware;
  final String? pollNote;

  int _polls = 0;
  int _rows = 0;
  int _markers = 0;

  /// Data rows written (polls, readings, faults, markers; not the header).
  int get rows => _rows;
  int get polls => _polls;
  int get markers => _markers;

  int _ms(DateTime at) => at.difference(startedAt).inMilliseconds;

  /// One poll: what was actually read ([full] or a partial group read),
  /// how long it took, and the active fault / alarm codes at that moment.
  void poll(
    ControllerReadout r, {
    required bool full,
    Duration? took,
    List<Object?> faultCodes = const [],
    List<Object?> alarmCodes = const [],
  }) {
    _polls++;
    final t = _ms(r.readAt);
    final b = StringBuffer();
    void row(String kind, String name,
        [Object? raw, Object? value, String? text]) {
      b
        ..write(t)
        ..write(',')
        ..write(_polls)
        ..write(',')
        ..write(kind)
        ..write(',')
        ..write(csvField(name))
        ..write(',')
        ..write(raw ?? '')
        ..write(',')
        ..write(value ?? '')
        ..write(',')
        ..write(csvField(text ?? ''))
        ..write('\n');
      _rows++;
    }

    row('poll', full ? 'full' : 'partial', null, took?.inMilliseconds);
    for (final v in r.values) {
      row('v', v.name, v.raw, v.value, v.text);
    }
    row('faults', 'fault_codes', null, null, faultCodes.join(';'));
    row('faults', 'alarm_codes', null, null, alarmCodes.join(';'));
    append(b.toString());
  }

  /// An owner marker ("Pedal down") at [at].
  void marker(String label, DateTime at) {
    _markers++;
    _rows++;
    final l = csvField(label);
    append('${_ms(at)},$_polls,marker,$l,,,$l\n');
  }
}

/// [s] as a CSV field: quoted when it holds a comma, quote or line break.
String csvField(String s) {
  if (!s.contains(RegExp('[",\r\n]'))) return s;
  return '"${s.replaceAll('"', '""')}"';
}

/// The owner's marker buttons, in order.
const kRecorderMarkers = [
  'Park brake ON',
  'Park brake OFF',
  'Pedal down',
  'Pedal up',
  'Throttle',
  'Neutral',
  'Forward',
  'Reverse',
];

/// File name for a recording started at [t]: `20261026-140215.csv`.
String recordingFileName(DateTime t) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}${two(t.month)}${two(t.day)}-'
      '${two(t.hour)}${two(t.minute)}${two(t.second)}.csv';
}
