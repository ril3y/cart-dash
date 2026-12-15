import 'dart:async';

import 'package:lester_protocol/lester_protocol.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

import 'charger_command_link.dart';
import 'confirmed_intent.dart';
import 'lester_history.dart';
import 'source_mode.dart';

/// Dash label for a charger status: `idle`, `bulk`, `absorb`, `finish`,
/// `equalize`, `balance` or `phase N` (1-based) for profiles with more
/// phases. Equalize/balance come from the post-charge state (status 11),
/// which the library reads on firmware that supports it.
String chargerStage(ChargerStatus s) {
  if (s.equalizeActive) return 'equalize';
  if (s.balanceActive) return 'balance';
  return switch (s.chargePhase) {
    < 0 => 'idle',
    0 => 'bulk',
    1 => 'absorb',
    2 => 'finish',
    final p => 'phase ${p + 1}',
  };
}

/// Holds the one [ChargerSession] and mirrors it onto the bus. It never sets
/// the clock (the session runs with `syncClockOnConnect: false`; see
/// `ClockSyncPolicy`) and sends a charger command only from [send], which
/// only `ChargerCommandGate` calls (live mode, after a confirmed intent and
/// every gate check). This is cart_core's one charger write path.
class ChargerBusSource implements ChargerCommandLink, LesterHistoryLink {
  ChargerBusSource({
    required ChargerTransport transport,
    required BusWriter writer,
    required this.mode,
    Duration pollInterval = const Duration(seconds: 6),
    DateTime Function()? clock,
  })  : _writer = writer,
        _now = clock ?? DateTime.now,
        _session = ChargerSession(transport,
            pollInterval: pollInterval, syncClockOnConnect: false);

  final SourceMode mode;
  final BusWriter _writer;
  final DateTime Function() _now;
  final ChargerSession _session;
  final _subs = <StreamSubscription<Object?>>[];
  bool _released = false;
  bool _started = false;

  String get source => 'charger.${mode.name}';
  bool get released => _released;
  SessionPhase get phase => _session.state.phase;
  ChargerStatus? get lastStatus => _session.lastStatus;
  Heartbeat? get lastHeartbeat => _session.lastHeartbeat;
  ChargerInfo? get info => _session.info;

  void start() {
    if (_started) return;
    _started = true;
    _subs
      ..add(_session.states.listen(_onState))
      ..add(_session.statuses.listen(_onStatus))
      ..add(_session.heartbeats.listen(_onHeartbeat))
      ..add(_session.otherClientSuspectedChanges
          .listen((v) => _put(Keys.chargerOtherClient, v)));
    _put(Keys.chargerReleased, _released);
    _put(Keys.chargerOtherClient, false);
    // Released before start (a source switch after "Release charger"): stay
    // off the charger until reclaimed.
    if (_released) {
      _put(Keys.chargerLink, 'released');
      return;
    }
    _session.start();
  }

  /// Polls now (tests, and "refresh" in the UI) and publishes the result
  /// before returning. Null when not ready or when a poll was already in
  /// flight (its result arrives through the normal stream).
  Future<ChargerStatus?> refresh() async {
    final s = await _session.refresh();
    if (s != null) _onStatus(s);
    return s;
  }

  /// "Release charger" (spec 0.2): drop the BLE link so the phone can
  /// connect. Values stay on the bus as stale (last known). Before [start]
  /// it only marks the source released, so [start] never connects.
  Future<void> release() async {
    if (_released) return;
    _released = true;
    _charging = null;
    _wasReady = false;
    if (!_started) return;
    await _session.stop();
    _writer.markStale(namespace: Namespace.charger);
    _put(Keys.chargerLink, 'released');
    _put(Keys.chargerReleased, true);
  }

  @override
  bool get ready => !_released && _session.state.isReady;

  // ---- history read path (read-only; checked by no_command_surface_test)
  // LesterHistoryLink: the cycle count and history records, nothing else,
  // at low priority behind the status poll.

  @override
  int get connectionGeneration => _connectionGeneration;
  int _connectionGeneration = 0;

  @override
  String? get serial => _session.info?.serialNumber;

  @override
  bool? get charging => _charging;

  @override
  int get chargesEnded => _chargesEnded;

  /// Charging, by a status read on the current connection (null: none yet).
  bool? _charging;
  bool _wasReady = false;
  int _chargesEnded = 0;

  @override
  double? get maxChargeAmps => _session.info?.maxCurrent?.toDouble();

  @override
  Future<int> totalCycles() =>
      _history((c) => c.getStatusInt(StatusField.totalChargeCycles));

  @override
  Future<HistoryRecord> record(int index) =>
      _history((c) => c.historyRecord(index));

  /// Status 16, on firmware that has it (x.1.8 and later).
  @override
  Future<int?> minutesSinceLastCharge() async {
    if (!(_session.info?.firmware.supportsMultiCharger ?? false)) return null;
    return _history(
        (c) => c.getStatusInt(StatusField.lastChargeCycleEndedTime));
  }

  Future<T> _history<T>(Future<T> Function(ChargerClient c) read) {
    if (_released) return Future.error(StateError('charger released'));
    return _session.withClient(read, lowPriority: true);
  }
  // ---- end of the history read path

  /// The one charger write path: Start → `startCharge`, Stop →
  /// `stopCharge`, through the session (throws when not connected) and the
  /// library's write allowlist.
  @override
  Future<void> send(ChargerCommand command) {
    if (_released) return Future.error(StateError('charger released'));
    return _session.withClient((c) => switch (command) {
          ChargerCommand.start => c.startCharge(),
          ChargerCommand.stop => c.stopCharge(),
        });
  }

  @override
  Future<void> poll() => refresh();

  /// Skip the reconnect backoff and try now (the Charging screen's Retry).
  void retryNow() {
    if (!_released) _session.retryNow();
  }

  /// Take the link back after [release].
  void reclaim() {
    if (!_released) return;
    _released = false;
    if (!_started) return;
    _put(Keys.chargerReleased, false);
    _session.start();
  }

  void _put(String key, Object? value, {DateTime? at, bool fresh = true}) =>
      _writer.put(key, value,
          quality: fresh ? mode.quality : SignalQuality.stale,
          source: source,
          at: at ?? _now());

  void _onState(SessionState s) {
    if (_released) return;
    // A status from before this connection says nothing about now.
    if (s.phase != SessionPhase.ready || !_wasReady) _charging = null;
    if (s.phase == SessionPhase.ready && !_wasReady) _connectionGeneration++;
    _wasReady = s.phase == SessionPhase.ready;
    _put(Keys.chargerLink, s.phase.name);
    if (s.phase == SessionPhase.reconnecting) {
      _writer.markStale(source: source);
    }
  }

  void _onStatus(ChargerStatus s) {
    if (_released) return;
    if ((_charging ?? false) && !s.charging) _chargesEnded++;
    _charging = s.charging;
    final at = _now();
    _put(Keys.chargerCharging, s.charging, at: at);
    _put(Keys.chargerPhase, s.chargePhase, at: at);
    _put(Keys.chargerStage, chargerStage(s), at: at);
    _put(Keys.chargerSocPct, s.stateOfCharge.percent, at: at);
    _put(Keys.chargerMinutesLeft, s.minutesRemaining, at: at);
    _put(Keys.chargerAmpHours, s.ampHoursInCharge, at: at);
    // Null when idle or unreadable: the session recorder then dates the
    // charge from when it first saw it.
    _put(Keys.chargerMinutesCharging, s.minutesCharging, at: at);
    if (s.acVoltage != null) _put(Keys.chargerAcVolts, s.acVoltage, at: at);
    if (s.batteryTempC != null) {
      _put(Keys.chargerBatteryTempC, s.batteryTempC, at: at);
    }
    if (s.activeProfileNumber != null) {
      _put(Keys.chargerProfile, s.activeProfileNumber, at: at);
    }
  }

  void _onHeartbeat(Heartbeat hb) {
    if (_released) return;
    final at = _now();
    _put(Keys.chargerVolts, hb.voltage, at: at);
    _put(Keys.chargerAmps, hb.current, at: at);
    _put(Keys.chargerAcPresent, hb.acPresent, at: at);
    _put(Keys.chargerLedFault, hb.fault?.name, at: at);
  }

  Future<void> dispose() async {
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    await _session.stop();
    await _session.dispose();
  }
}
