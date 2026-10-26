import 'package:vehicle_bus/vehicle_bus.dart';

import '../bus_model.dart';

/// A single declared read scope from a mini-app manifest `capabilities` list.
///
/// Grammar (nothing else is accepted, so a typo fails loudly at load time):
///
///  * `bus.read`                 — every readable bus key.
///  * `bus.read.<namespace>`     — every key in a [Namespace] (e.g.
///    `bus.read.pack`, `bus.read.charger`).
///  * `bus.read.<namespace>.<name>` — one exact key (e.g.
///    `bus.read.pack.voltage`).
///
/// There is deliberately no write scope in this grammar: a mini-app can never
/// declare, and the host can never grant, anything but reads. See
/// [VehicleReadApi] for how this is enforced at the data boundary.
class ReadScope {
  const ReadScope._(this._matcher, this.raw);

  /// The original capability string (for diagnostics / the Apps list).
  final String raw;

  final bool Function(String key) _matcher;

  bool matches(String key) => _matcher(key);

  /// Parses one capability string, or throws [FormatException] if it is not a
  /// recognised read scope or references an unknown namespace/key.
  factory ReadScope.parse(String capability) {
    final cap = capability.trim();
    if (cap == 'bus.read') {
      return ReadScope._((_) => true, cap);
    }
    if (!cap.startsWith('bus.read.')) {
      throw FormatException('unknown capability "$capability" '
          '(expected "bus.read", "bus.read.<namespace>" or '
          '"bus.read.<namespace>.<key>")');
    }
    final rest = cap.substring('bus.read.'.length);
    if (rest.isEmpty) {
      throw FormatException('empty read scope in "$capability"');
    }
    final dot = rest.indexOf('.');
    if (dot < 0) {
      // bus.read.<namespace>
      final ns = _namespace(rest);
      if (ns == null) {
        throw FormatException('unknown bus namespace "$rest" in "$capability"');
      }
      final prefix = '${ns.name}.';
      return ReadScope._((k) => k.startsWith(prefix), cap);
    }
    // bus.read.<namespace>.<name> -> an exact key.
    final key = rest;
    if (Keys.spec(key) == null) {
      throw FormatException('unknown bus key "$key" in "$capability"');
    }
    return ReadScope._((k) => k == key, cap);
  }

  static Namespace? _namespace(String name) {
    for (final n in Namespace.values) {
      if (n.name == name) return n;
    }
    return null;
  }
}

/// One permitted, formatted bus reading handed to a mini-app.
class VehicleValue {
  const VehicleValue({
    required this.key,
    required this.value,
    required this.text,
    required this.unit,
    required this.stale,
    required this.present,
  });

  final String key;

  /// The raw value (num / bool / String / List), or null when not present.
  final Object? value;

  /// Display string with unit, e.g. `50.4 V`, `96 %`, `—` when absent.
  final String text;
  final String? unit;

  /// True when a value exists but the bus has marked it stale.
  final bool stale;

  /// True when the bus currently has any value for this key.
  final bool present;
}

/// READ-ONLY facade over the vehicle bus for a single mini-app.
///
/// THIS IS THE ENTIRE SURFACE a mini-app's data can come from. By design it
/// has:
///
///  * no write methods of any kind;
///  * no handle to [CartCore], `ChargerClient`, `ChargerTransport`, the
///    FreeMASTER/EXCAR client, `cart_core`'s command / confirmed-intent gates
///    or any setter; and
///  * no way to read a key the mini-app's manifest did not ask for (a value
///    the app did not declare is never even built into its content).
///
/// It wraps the UI's [BusModel], which is itself read-only (subscribing never
/// triggers a driver read). Scoping is the union of the manifest's declared
/// [ReadScope]s.
class VehicleReadApi {
  VehicleReadApi(this._bus, List<ReadScope> scopes)
      : _scopes = List.unmodifiable(scopes);

  final BusModel _bus;
  final List<ReadScope> _scopes;

  /// Whether this mini-app is permitted to read [key] at all.
  bool permits(String key) =>
      Keys.spec(key) != null && _scopes.any((s) => s.matches(key));

  /// Every known bus key this mini-app is permitted to read.
  Iterable<String> get permittedKeys => Keys.byKey.keys.where(permits);

  /// A formatted reading for [key], or null when the key is unknown or the
  /// mini-app is not permitted to read it. There is no overload that writes.
  VehicleValue? read(String key) {
    if (!permits(key)) return null;
    final spec = Keys.spec(key)!;
    final signal = _bus[key];
    final raw = signal?.value;
    return VehicleValue(
      key: key,
      value: raw,
      text: _format(raw, spec),
      unit: spec.unit,
      stale: _bus.stale(key),
      present: signal != null,
    );
  }

  static String _format(Object? value, KeySpec spec) {
    if (value == null) return '—';
    if (value is bool) return value ? 'on' : 'off';
    if (value is List) return value.join(', ');
    if (value is num) {
      final n = _number(value, spec.unit);
      return spec.unit == null ? n : '$n ${spec.unit}';
    }
    return value.toString();
  }

  static String _number(num v, String? unit) {
    final d = v.toDouble();
    // Whole-number units (%, rpm) read best without decimals; everything
    // else keeps one decimal unless it is already whole.
    final decimals = switch (unit) {
      '%' || 'rpm' || 'min' => 0,
      _ => (d == d.roundToDouble()) ? 0 : 1,
    };
    return d.toStringAsFixed(decimals);
  }
}
