import 'dart:async';

import 'keys.dart';
import 'scopes.dart';
import 'signal.dart';

/// A batch of changed signals, keyed by signal key. Only the newest value of
/// each key since the previous batch is included.
typedef SignalBatch = Map<String, Signal>;

/// The read side of the vehicle bus. Widgets, built-in apps and the mini-app
/// host get this; only `cart_core` holds the [BusWriter].
///
/// Subscribing never triggers a read on any driver: the poll plan is fixed
/// in `cart_core`. A subscriber only chooses which keys it sees and how often
/// (at most [kMaxSubscriberHz]).
class VehicleBus {
  final Map<String, Signal> _latest = {};
  final List<_Subscriber> _subs = [];
  BusWriter? _writer;
  bool _closed = false;

  /// The single writer. Throws if it was already claimed.
  BusWriter claimWriter() {
    if (_writer != null) throw StateError('the bus writer is already claimed');
    return _writer = BusWriter._(this);
  }

  Signal? latest(String key) => _latest[key];

  /// Latest value of every key the [scopes] allow (all keys by default).
  Map<String, Signal> snapshot({ScopeSet? scopes}) => Map.unmodifiable({
        for (final e in _latest.entries)
          if (scopes == null || scopes.allows(e.key)) e.key: e.value
      });

  /// Subscribes to [patterns] (exact keys or `ns.*`).
  ///
  /// - [scopes]: the subscriber's grants; any pattern naming a key outside
  ///   them throws [ScopeViolation] (default: everything, for built-ins).
  /// - [maxHz]: requested rate, clamped to `(0, min(scope caps, 10)]`.
  ///   Updates in between are coalesced: newest value per key wins.
  /// - [replayLatest]: the first batch carries the current values.
  BusSubscription subscribe(Iterable<String> patterns,
      {ScopeSet? scopes,
      double maxHz = kMaxSubscriberHz,
      bool replayLatest = true}) {
    if (_closed) throw StateError('bus closed');
    final grants = scopes ?? ScopeSet.all;
    final keys = <String>{};
    for (final p in patterns) {
      keys.addAll(grants.resolve(p));
    }
    if (keys.isEmpty) throw ArgumentError('no keys to subscribe to');
    if (!(maxHz > 0)) throw ArgumentError.value(maxHz, 'maxHz', 'must be > 0');
    var hz = maxHz;
    for (final k in keys) {
      final cap = grants.rateCapFor(k);
      if (cap < hz) hz = cap;
    }
    final sub = _Subscriber(this, keys, hz);
    _subs.add(sub);
    if (replayLatest) {
      for (final k in keys) {
        final s = _latest[k];
        if (s != null) sub.offer(s);
      }
    }
    return sub.handle;
  }

  int get subscriberCount => _subs.length;

  void _publish(Signal s) {
    final spec = Keys.spec(s.key);
    if (spec == null) {
      throw ArgumentError.value(s.key, 'key', 'not a registered bus key');
    }
    if (!spec.accepts(s.value)) {
      throw ArgumentError.value(
          s.value, s.key, 'expected a ${spec.kind.name} value');
    }
    final prev = _latest[s.key];
    _latest[s.key] = s;
    if (prev != null && prev.sameReading(s)) return;
    for (final sub in List.of(_subs)) {
      if (sub.keys.contains(s.key)) sub.offer(s);
    }
  }

  Future<void> close() async {
    _closed = true;
    for (final s in List.of(_subs)) {
      await s.cancel();
    }
  }
}

/// Write access to the bus. Exactly one exists per bus (`cart_core`'s).
class BusWriter {
  BusWriter._(this._bus);
  final VehicleBus _bus;

  VehicleBus get bus => _bus;

  /// Publishes one signal. Unknown keys and wrongly typed values throw.
  /// A value equal to the current one (same quality) updates the stored
  /// timestamp without waking subscribers.
  void publish(Signal s) => _bus._publish(s);

  void publishAll(Iterable<Signal> signals) => signals.forEach(publish);

  /// Shorthand: unit taken from the key registry.
  void put(String key, Object? value,
      {required SignalQuality quality,
      required String source,
      required DateTime at}) {
    publish(Signal(
        key: key,
        value: value,
        unit: Keys.spec(key)?.unit,
        quality: quality,
        timestamp: at,
        source: source));
  }

  /// Marks every fresh signal older than its key's `maxAge` as stale.
  /// Returns how many changed.
  int sweepStale(DateTime now) {
    var n = 0;
    for (final s in List.of(_bus._latest.values)) {
      final maxAge = Keys.spec(s.key)?.maxAge;
      if (maxAge == null || s.isStale) continue;
      if (now.difference(s.timestamp) > maxAge) {
        _bus._publish(s.toStale());
        n++;
      }
    }
    return n;
  }

  /// Marks every signal from [source] (or of [namespace]) stale, e.g. when
  /// a link drops.
  int markStale({String? source, Namespace? namespace}) {
    var n = 0;
    for (final s in List.of(_bus._latest.values)) {
      if (s.isStale) continue;
      if (source != null && s.source != source) continue;
      if (namespace != null && Namespace.of(s.key) != namespace) continue;
      _bus._publish(s.toStale());
      n++;
    }
    return n;
  }
}

class BusSubscription {
  BusSubscription._(this._sub);
  final _Subscriber _sub;

  /// Coalesced batches, at most [effectiveHz] per second.
  Stream<SignalBatch> get batches => _sub.controller.stream;

  /// Every signal of every batch, in order.
  Stream<Signal> get signals => batches.expand((b) => b.values);

  Set<String> get keys => _sub.keys;
  double get effectiveHz => _sub.hz;
  Duration get period => _sub.period;
  Future<void> cancel() => _sub.cancel();
}

class _Subscriber {
  _Subscriber(this.bus, Set<String> keys, this.hz)
      : keys = Set.unmodifiable(keys),
        period = Duration(microseconds: (1e6 / hz).round()) {
    handle = BusSubscription._(this);
  }

  final VehicleBus bus;
  final Set<String> keys;
  final double hz;
  final Duration period;
  late final BusSubscription handle;
  final controller = StreamController<SignalBatch>();
  final _pending = <String, Signal>{};
  Timer? _cooldown;
  bool _cancelled = false;

  /// Leading edge: deliver at once when idle, then at most once per
  /// [period]; anything arriving in between is coalesced (newest wins) and
  /// delivered when the period ends.
  void offer(Signal s) {
    if (_cancelled) return;
    _pending[s.key] = s;
    if (_cooldown == null) _flush();
  }

  void _flush() {
    if (_cancelled) return;
    if (_pending.isEmpty) {
      _cooldown = null;
      return;
    }
    controller.add(Map.unmodifiable(Map.of(_pending)));
    _pending.clear();
    _cooldown = Timer(period, _flush);
  }

  Future<void> cancel() async {
    if (_cancelled) return;
    _cancelled = true;
    _cooldown?.cancel();
    bus._subs.remove(this);
    // Not awaited: a close only completes once a listener sees it.
    unawaited(controller.close());
  }
}
