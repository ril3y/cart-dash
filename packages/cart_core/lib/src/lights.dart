import 'dart:async';

import 'package:vehicle_bus/vehicle_bus.dart';

/// Where `body.lights` comes from.
///
/// Real sources come from the app (its HeadUnit layer: the head unit's ILL
/// wire on the cart's 12 V headlight feed, `sys.qf.vehicle.headlight_state`
/// on the QF firmware), chosen by the owner through a
/// [SelectableLightsInput]. The motor controller has no light inputs.
abstract interface class LightsInput {
  /// Each new reading; null = the input no longer senses the lights (its
  /// source was switched off), so `body.lights` goes unknown.
  Stream<bool?> get changes;
  bool? get current;
  String get source;
  SignalQuality get quality;
}

/// Developer toggle standing in for the ILL broadcast.
class SimLightsToggle implements LightsInput {
  SimLightsToggle({bool initial = false}) : _on = initial;

  bool _on;
  final _changes = StreamController<bool>.broadcast(sync: true);

  @override
  Stream<bool> get changes => _changes.stream;
  @override
  bool get current => _on;
  @override
  String get source => 'body.sim';
  @override
  SignalQuality get quality => SignalQuality.sim;

  void set(bool on) {
    if (on == _on) return;
    _on = on;
    _changes.add(on);
  }

  void toggle() => set(!_on);

  Future<void> dispose() => _changes.close();
}

/// No lights input wired (real cart data before the head unit's ILL
/// broadcast is read): `body.lights` is never published, so nothing claims
/// the lights are on or off.
class NoLightsInput implements LightsInput {
  const NoLightsInput();
  @override
  Stream<bool> get changes => const Stream.empty();
  @override
  bool? get current => null;
  @override
  String get source => 'body.none';
  @override
  SignalQuality get quality => SignalQuality.live;
}

/// The owner's choice of headlight input (the app's Lighting settings),
/// switchable while running: [select] another input, or null for none.
/// Switching to none publishes null, so `body.lights` goes unknown and
/// nothing shows the lights on.
class SelectableLightsInput implements LightsInput {
  SelectableLightsInput([LightsInput? initial]) {
    select(initial);
  }

  LightsInput? _inner;
  StreamSubscription<bool?>? _sub;
  final _changes = StreamController<bool?>.broadcast(sync: true);

  /// The chosen input (null: none).
  LightsInput? get selected => _inner;

  void select(LightsInput? input) {
    if (identical(input, _inner) && _sub != null) return;
    final had = _inner != null;
    unawaited(_sub?.cancel());
    _sub = null;
    _inner = input;
    if (input == null) {
      if (had) _changes.add(null);
      return;
    }
    _sub = input.changes.listen(_changes.add);
    final c = input.current;
    if (c != null || had) _changes.add(c);
  }

  @override
  Stream<bool?> get changes => _changes.stream;
  @override
  bool? get current => _inner?.current;
  @override
  String get source => _inner?.source ?? 'body.none';
  @override
  SignalQuality get quality => _inner?.quality ?? SignalQuality.live;

  Future<void> dispose() async {
    await _sub?.cancel();
    await _changes.close();
  }
}

/// Mirrors a [LightsInput] onto `body.lights`.
class BodyLightsSource {
  BodyLightsSource(this.input, this._writer, {DateTime Function()? clock})
      : _now = clock ?? DateTime.now;

  final LightsInput input;
  final BusWriter _writer;
  final DateTime Function() _now;
  StreamSubscription<bool?>? _sub;

  void start() {
    final c = input.current;
    if (c != null) _publish(c);
    _sub ??= input.changes.listen(_publish);
  }

  void _publish(bool? on) => _writer.put(Keys.bodyLights, on,
      quality: input.quality, source: input.source, at: _now());

  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
  }
}
