/// The bus key and scope tables, straight from the vehicle_bus registry
/// (`Keys.specs`, `Scope.values`): what docs/reference/bus-keys.md and
/// docs/reference/scopes.md show between their generated markers.
library;

import 'package:cart_log/cart_log.dart'
    show MemoryLogStore, Recorder, SessionDetector;
import 'package:vehicle_bus/vehicle_bus.dart';

/// A table cell: pipes escaped, line breaks flattened.
String cell(String s) =>
    s.replaceAll('|', r'\|').replaceAll(RegExp(r'\s*\n\s*'), ' ').trim();

/// `5 s`, `1 min`, `1.5 s`.
String duration(Duration d) {
  if (d.inMilliseconds % 60000 == 0) return '${d.inMinutes} min';
  if (d.inMilliseconds % 1000 == 0) return '${d.inSeconds} s';
  return '${d.inMilliseconds / 1000} s';
}

String _number(double v) =>
    v == v.roundToDouble() ? v.toInt().toString() : v.toString();

String _cadence(RecordHint r) {
  final on =
      r.deadband == 0 ? 'any change' : 'a change of ${_number(r.deadband)}';
  return 'every ${duration(r.every)} or on $on';
}

/// The session detectors the recorder runs by default (charge, trip).
List<SessionDetector> defaultDetectors() =>
    Recorder(MemoryLogStore()).detectors;

/// Session types whose detector selects [key] for logging.
List<String> loggedBy(String key, List<SessionDetector> detectors) => [
      for (final d in detectors)
        if (d.signals.contains(key)) d.type
    ];

/// How the recorder samples [s] while a session that selects it is open:
/// the key's own hint, or the recorder's default.
String sampling(KeySpec s) => s.record == null
    ? 'default (${_cadence(Recorder.defaultHint)})'
    : _cadence(s.record!);

/// Scope ids that grant [key], in [Scope] order.
List<String> grantingScopes(String key) => [
      for (final s in Scope.values)
        if (s.grants(key)) s.id
    ];

/// One section per namespace (registry order within it).
String busKeysTable([List<SessionDetector>? detectors]) {
  final ds = detectors ?? defaultDetectors();
  final out = StringBuffer()
    ..writeln()
    ..writeln('${Keys.specs.length} keys in ${Namespace.values.length} '
        'namespaces.')
    ..writeln();
  for (final ns in Namespace.values) {
    final specs = [
      for (final s in Keys.specs)
        if (s.namespace == ns) s
    ];
    out
      ..writeln('### `${ns.name}.*`')
      ..writeln();
    if (specs.isEmpty) {
      out
        ..writeln('No keys.')
        ..writeln();
      continue;
    }
    out
      ..writeln('| Key | Type | Unit | Stale after | Logged in sessions '
          '| Log sampling | Native scopes | Meaning |')
      ..writeln('|---|---|---|---|---|---|---|---|');
    for (final s in specs) {
      final scopes = grantingScopes(s.key);
      final row = [
        '`${s.key}`',
        s.kind.name,
        cell(s.unit ?? ''),
        s.maxAge == null ? 'no age limit' : duration(s.maxAge!),
        switch (loggedBy(s.key, ds)) {
          [] => 'none',
          final types => types.join(', '),
        },
        sampling(s),
        scopes.isEmpty ? 'none' : scopes.map((id) => '`$id`').join(', '),
        cell(s.description),
      ];
      out.writeln('| ${row.join(' | ')} |');
    }
    out.writeln();
  }
  return out.toString();
}

/// Every scope: id, patterns, rate cap, how many keys it grants.
String scopesTable() {
  final out = StringBuffer()
    ..writeln()
    ..writeln('${Scope.values.length} scopes. A subscriber never gets more '
        'than ${_number(kMaxSubscriberHz)} Hz on any key, whatever its '
        'scopes allow.')
    ..writeln()
    ..writeln('| Native scope id | Grants | Rate cap | Keys granted |')
    ..writeln('|---|---|---|---|');
  for (final s in Scope.values) {
    final keys = Keys.specs.where((k) => s.grants(k.key)).length;
    out.writeln('| `${s.id}` | '
        '${s.patterns.map((p) => '`$p`').join(', ')} | '
        '${_number(s.maxHz)} Hz | $keys |');
  }
  final ungranted = [
    for (final k in Keys.specs)
      if (grantingScopes(k.key).isEmpty) k.key
  ];
  out
    ..writeln()
    ..writeln(ungranted.isEmpty
        ? 'Every key is granted by at least one scope.'
        : 'Keys no scope grants (built-in apps only): '
            '${ungranted.map((k) => '`$k`').join(', ')}.');
  return out.toString();
}
