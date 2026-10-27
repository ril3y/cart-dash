import 'dart:async';

import 'package:vehicle_bus/vehicle_bus.dart';

/// Where `body.lights` comes from.
///
/// Real source (not wired yet; it would come from the app's HeadUnit layer):
/// the head unit's ILL wire on the cart's 12 V headlight feed, reported by
/// the QF001 firmware as the `com.qf.action.headlight_state` broadcast
/// (unverified). The motor controller has no light inputs.
abstract interface class LightsInput {
  Stream<bool> get changes;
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

/// Mirrors a [LightsInput] onto `body.lights`.
class BodyLightsSource {
  BodyLightsSource(this.input, this._writer, {DateTime Function()? clock})
      : _now = clock ?? DateTime.now;

  final LightsInput input;
  final BusWriter _writer;
  final DateTime Function() _now;
  StreamSubscription<bool>? _sub;

  void start() {
    final c = input.current;
    if (c != null) _publish(c);
    _sub ??= input.changes.listen(_publish);
  }

  void _publish(bool on) => _writer.put(Keys.bodyLights, on,
      quality: input.quality, source: input.source, at: _now());

  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
  }
}
