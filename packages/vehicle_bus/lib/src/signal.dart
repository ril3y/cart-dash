/// Where a value came from and how far it can be trusted right now.
enum SignalQuality {
  /// Fresh from real hardware (serial cable, BLE, TCP bridge to hardware).
  live,

  /// The last good value, kept on screen greyed out: too old, the read
  /// failed, or the newest sample was rejected.
  stale,

  /// Fresh from a simulator.
  sim,

  /// Fresh from a recorded capture.
  replay;

  /// True for every quality except [stale].
  bool get isFresh => this != stale;
}

/// One value on the vehicle bus.
///
/// Values are plain Dart data: `num`, `bool`, `String`, `List` of those, or
/// null (known to be "nothing", e.g. no active limit). Lists are copied into
/// unmodifiable lists so a subscriber can never change what another one sees.
class Signal {
  Signal({
    required this.key,
    required Object? value,
    required this.quality,
    required this.timestamp,
    required this.source,
    this.unit,
  }) : value = value is List ? List<Object?>.unmodifiable(value) : value;

  final String key;
  final Object? value;

  /// Display unit ("mph", "V", "A", "%", "°C", ...), null when unitless.
  final String? unit;
  final SignalQuality quality;

  /// When the value was measured (not when it was published).
  final DateTime timestamp;

  /// Which source produced it, e.g. `excar.sim`, `charger.sim`,
  /// `derived.limit`, `platform.ill`.
  final String source;

  bool get isFresh => quality.isFresh;
  bool get isStale => quality == SignalQuality.stale;

  double? get asDouble =>
      switch (value) { final num v => v.toDouble(), _ => null };
  int? get asInt => switch (value) { final num v => v.round(), _ => null };
  bool? get asBool => switch (value) { final bool v => v, _ => null };
  String? get asString => switch (value) { final String v => v, _ => null };
  List<Object?>? get asList =>
      switch (value) { final List<Object?> v => v, _ => null };

  /// The same value, marked stale (keeps the original timestamp).
  Signal toStale() => isStale
      ? this
      : Signal(
          key: key,
          value: value,
          unit: unit,
          quality: SignalQuality.stale,
          timestamp: timestamp,
          source: source);

  /// Same key, value, unit and quality (timestamps and sources may differ).
  bool sameReading(Signal other) =>
      key == other.key &&
      quality == other.quality &&
      unit == other.unit &&
      _valueEquals(value, other.value);

  static bool _valueEquals(Object? a, Object? b) {
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!_valueEquals(a[i], b[i])) return false;
      }
      return true;
    }
    return a == b;
  }

  @override
  String toString() =>
      'Signal($key=$value${unit ?? ''} ${quality.name} from $source)';
}
