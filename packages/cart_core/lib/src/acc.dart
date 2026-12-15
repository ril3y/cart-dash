import 'dart:async';

import 'package:vehicle_bus/vehicle_bus.dart';

/// The head unit's ACC input. A missing or unrecognised reading is unknown.
abstract interface class AccInput {
  bool? get current;
  Stream<bool?> get changes;
  String get source;
  SignalQuality get quality;
}

/// Mirrors an ACC wire known to follow the cart key. It subscribes to a
/// platform-owned input and withdraws the last reading when the input ends.
class BodyAccSource {
  BodyAccSource(this.input, this._writer,
      {DateTime Function()? clock, this.onAvailability})
      : _now = clock ?? DateTime.now;

  final AccInput input;
  final BusWriter _writer;
  final DateTime Function() _now;
  final void Function(bool available)? onAvailability;
  StreamSubscription<bool?>? _subscription;
  bool _known = false;
  bool _listening = false;
  bool _observed = false;

  void start() {
    if (_listening) return;
    _listening = true;
    _observed = false;
    try {
      _subscription = input.changes.listen(_observe,
          onError: (Object _) => _unavailable(), onDone: _unavailable);
      final seed = input.current;
      if (!_observed && seed != null) _observe(seed);
    } on Object {
      _unavailable();
    }
  }

  void _unavailable() {
    _observe(null);
  }

  void _observe(bool? value) {
    if (!_listening) return;
    _observed = true;
    onAvailability?.call(value != null);
    // An explicitly unknown platform observation is an event even before
    // the first known value. A pending initial seed is silent.
    _publish(value, observed: true);
  }

  void _publish(bool? value, {bool observed = false}) {
    if (!observed && value == null && !_known) return;
    _known = value != null;
    _writer.put(Keys.bodyAcc, value,
        source: input.source, quality: input.quality, at: _now());
  }

  Future<void> stop() async {
    _listening = false;
    _publish(null);
    await _subscription?.cancel();
    _subscription = null;
  }
}
