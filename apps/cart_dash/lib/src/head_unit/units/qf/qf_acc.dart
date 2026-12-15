import 'dart:async';

import 'package:cart_core/cart_core.dart';
import 'package:flutter/services.dart';

/// QF's physical ACC input. Native code reads it on subscribe, resume and
/// either ACC broadcast. With no listeners the receiver is unregistered.
class QfAccInput implements AccInput {
  factory QfAccInput({Stream<Object?>? events}) =>
      events == null ? _physical : QfAccInput._(events);

  QfAccInput._(this._events) {
    _changes = StreamController<bool?>.broadcast(
      onListen: _listen,
      onCancel: _cancel,
    );
  }

  // A replacement backend can read the latest observation while the old
  // one is still subscribed to this one physical receiver.
  static final _physical = QfAccInput._(
    const EventChannel('cartdash/qfacc/events').receiveBroadcastStream(),
  );
  final Stream<Object?> _events;
  late final StreamController<bool?> _changes;
  StreamSubscription<Object?>? _subscription;
  Timer? _seedDeadline;
  bool? _current;
  int _generation = 0;

  void _listen() {
    final generation = ++_generation;
    void report(bool? value) {
      if (_generation != generation) return;
      _seedDeadline?.cancel();
      _current = value;
      _changes.add(value);
    }

    // EventChannel reports a missing native handler via FlutterError, outside
    // its data stream. A missing first observation must still reach the core.
    _seedDeadline = Timer(const Duration(seconds: 2), () => report(null));
    _subscription = _events.listen(
      (event) => report(event is bool ? event : null),
      onError: (Object _, StackTrace __) => report(null),
      onDone: () => report(null),
    );
  }

  void _cancel() {
    _generation++;
    _seedDeadline?.cancel();
    _current = null;
    unawaited(_subscription?.cancel());
    _subscription = null;
  }

  @override
  bool? get current => _current;
  @override
  Stream<bool?> get changes => _changes.stream;
  @override
  String get source => 'hu.acc';
  @override
  SignalQuality get quality => SignalQuality.live;
}
