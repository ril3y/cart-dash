import 'dart:async';
import 'dart:typed_data';

import 'package:excar_driver/excar_driver.dart';
import 'package:excar_protocol/excar_protocol.dart';
import 'package:excar_tables/excar_tables.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

import 'source_mode.dart';

const double _kmhPerMph = 1.609344;

/// Runs the read-only EXCAR controller (any [SerialLink]: simulated, replay,
/// TCP bridge, or later the real cable) and mirrors it onto the bus:
/// drive.*, pack.*, ctrl.*, fault.*, plus the derived `ctrl.limit_reason`.
/// `drive.brake_input` (BrakeDI) is published only where the table shows
/// BrakeDI for this controller's configuration ([brakeInputShown]).
///
/// Poll plan: the driver's fast lane (~10 Hz) and slow lane (round-robin),
/// plus the active fault/alarm masks (8 bytes each, read twice) every
/// [maskEveryCycles] cycles. Nothing a subscriber does changes this plan.
///
/// Internal to cart_core: never handed out (the link and the controller are
/// private), so nothing outside can issue its own reads.
class ExcarBusSource {
  ExcarBusSource({
    required SerialLink link,
    required ExcarTableStore tables,
    required BusWriter writer,
    required this.mode,
    this.limits = const LimitSettings(),
    this.maskEveryCycles = 10,
    ExcarControllerConfig controllerConfig = const ExcarControllerConfig(),
    this.pollerConfig = const PollerConfig(),
    DateTime Function()? clock,
  })  : _writer = writer,
        _now = clock ?? DateTime.now,
        _controller = ExcarController(link, tables, config: controllerConfig);

  final ExcarController _controller;
  final SourceMode mode;
  final LimitSettings limits;
  final int maskEveryCycles;
  final PollerConfig pollerConfig;
  final BusWriter _writer;
  final DateTime Function() _now;
  final _limitFilter = LimitReasonFilter();
  ExcarPoller? _poller;
  ExcarInfo? info;
  int _cycle = 0;
  bool _running = false;

  /// Sticky: once [stop] is called, [run] never (re)starts polling.
  bool _stopRequested = false;
  bool? _brakeShown;
  List<ActiveFault> _faults = const [];
  List<ActiveFault> _alarms = const [];

  String get source => 'excar.${mode.name}';
  bool get isRunning => _running;
  bool get stopRequested => _stopRequested;

  /// More consecutive failed transactions than allowed: reconnect.
  bool get needsReconnect => _controller.needsReconnect;

  /// Firmware table of the identified controller (null before [connect]).
  String? get tableName => info?.table;

  /// The identified controller's variable table and live SCALE values
  /// (null / empty before [connect]).
  VarTable? get varTable => _controller.table;
  Map<String, num> get scales => _controller.scales;

  /// Raw values of [vars] (READMEM on the bulk lane; [verified] reads
  /// every block twice).
  Future<Map<String, int>> readVars(Iterable<VarDef> vars,
          {bool verified = false}) =>
      _controller.readMany(vars, verified: verified);

  /// Whether the table shows BrakeDI for this controller's configuration
  /// (TFW-P0301..P0304: only with BrakeType 8, `1_DI`; TFW-P0300: by
  /// MotorControllerNo alone). Null until the variables it depends on have
  /// been read; an unreadable or unparsable condition counts as hidden.
  bool? get brakeInputShown => _brakeShown;

  /// Fault and alarm history + counters (bulk lane, read twice).
  Future<ExcarFaults> readFaults() => _controller.readFaults();
  List<ActiveFault> get activeFaults => _faults;
  List<ActiveFault> get activeAlarms => _alarms;

  void _linkState(String state) => _writer.put(Keys.ctrlLink, state,
      quality: mode.quality, source: source, at: _now());

  /// GETINFO, identity, table, scales, pointers. False (and `ctrl.link` =
  /// `off`) when the controller does not answer, e.g. key off.
  Future<bool> connect() async {
    _linkState('connecting');
    try {
      info = await _controller.connect();
    } on ExcarNoTargetException {
      _linkState('off');
      return false;
    } on ExcarTransactionException {
      _linkState('lost');
      return false;
    } on ExcarProtocolException {
      _linkState('lost');
      return false;
    }
    _poller = ExcarPoller(_controller, config: pollerConfig, clock: _now);
    _cycle = 0;
    _brakeShown = null;
    await _readBrakeShown();
    _linkState('connected');
    return true;
  }

  /// One poll cycle, published to the bus. Public for deterministic tests.
  Future<ExcarSnapshot> step() async {
    final p = _poller;
    if (p == null) throw StateError('connect() first');
    final snap = await p.pollOnce();
    if (maskEveryCycles > 0 && _cycle % maskEveryCycles == 0) {
      await _readMasks();
      if (_brakeShown == null) await _readBrakeShown();
    }
    _cycle++;
    _publish(snap);
    return snap;
  }

  /// Polls until [stop] or until the link needs a reconnect (then
  /// `ctrl.link` = `lost`, controller values go stale, and the owner of the
  /// link decides when to reconnect).
  Future<void> run() async {
    if (_running || _stopRequested) return;
    _running = true;
    try {
      while (_running && !_stopRequested) {
        final sw = Stopwatch()..start();
        await step();
        if (_controller.needsReconnect) {
          _lost();
          return;
        }
        final left = pollerConfig.fastPeriod - sw.elapsed;
        await Future<void>.delayed(left > Duration.zero ? left : Duration.zero);
      }
    } finally {
      _running = false;
    }
  }

  /// Ends [run] after the current cycle and keeps it from starting again
  /// (a stop that lands before [run] is not undone by it).
  void stop() {
    _stopRequested = true;
    _running = false;
  }

  void _lost() {
    _linkState('lost');
    for (final ns in [Namespace.drive, Namespace.pack, Namespace.fault]) {
      _writer.markStale(namespace: ns);
    }
    _writer.markStale(source: source);
    _linkState('lost');
  }

  Future<void> _readMasks() async {
    final ft = _controller.faultTable;
    if (ft == null) return;
    Future<List<ActiveFault>?> read(String ptr, {required bool alarms}) async {
      final addr = _controller.pointers[ptr];
      if (addr == null) return null;
      try {
        final b = await _controller.readMemVerified(addr, 8, lane: TxLane.slow);
        final bd = ByteData.sublistView(b);
        final e =
            (_controller.info?.bigEndian ?? false) ? Endian.big : Endian.little;
        return decodeActive(bd.getUint32(0, e), bd.getUint32(4, e), ft,
            alarms: alarms);
      } on ExcarTransactionException {
        return null;
      } on ExcarVerifyException {
        return null;
      } on ExcarProtocolException {
        return null;
      }
    }

    final at = _now();
    final f = await read('FaultStatusPointer', alarms: false);
    if (f != null) {
      _faults = f;
      _put(Keys.faultCodes, [for (final x in f) x.code], at);
      _put(Keys.faultNames, [for (final x in f) x.name], at);
    }
    final a = await read('AlarmStatusPointer', alarms: true);
    if (a != null) {
      _alarms = a;
      _put(Keys.alarmCodes, [for (final x in a) x.code], at);
      _put(Keys.alarmNames, [for (final x in a) x.name], at);
    }
  }

  /// Evaluates BrakeDI's display condition from the table (read twice);
  /// leaves [_brakeShown] null when the read fails, to retry with the masks.
  Future<void> _readBrakeShown() async {
    final t = _controller.table;
    if (t == null || !t.contains('BrakeDI')) {
      _brakeShown = false;
      return;
    }
    final text = t['BrakeDI'].showIf;
    if (text == null) {
      _brakeShown = true;
      return;
    }
    final ShowCondition cond;
    try {
      cond = ShowCondition.parse(text);
    } on FormatException {
      _brakeShown = false;
      return;
    }
    final needs = [
      for (final n in cond.variables)
        if (t.contains(n)) t[n]
    ];
    try {
      _brakeShown =
          cond.eval(await _controller.readMany(needs, verified: true));
    } on ExcarTransactionException {
      return;
    } on ExcarVerifyException {
      return;
    } on ExcarProtocolException {
      return;
    }
  }

  void _put(String key, Object? value, DateTime at, {bool fresh = true}) =>
      _writer.put(key, value,
          quality: fresh ? mode.quality : SignalQuality.stale,
          source: source,
          at: at);

  /// Publishes one reading (fresh or stale; never one that has no value).
  void _reading(ExcarSnapshot s, String name, String key,
      [num Function(num v)? map]) {
    final r = s[name];
    if (r == null || r.value == null || r.status == ReadingStatus.missing) {
      return;
    }
    final v = map == null ? r.value! : map(r.value!);
    _put(key, v, r.updatedAt ?? s.time, fresh: r.isFresh);
  }

  double? _fresh(ExcarSnapshot s, String name) {
    final r = s[name];
    return r != null && r.isFresh ? r.value?.toDouble() : null;
  }

  void _publish(ExcarSnapshot s) {
    _reading(s, 'VehSpeedKmh', Keys.speedKmh);
    _reading(s, 'VehSpeedKmh', Keys.speedMph, (v) => v / _kmhPerMph);
    _reading(s, 'MotorSpeed', Keys.motorRpm);
    _reading(s, 'ThroOpening', Keys.throttlePct);
    _reading(s, 'DCVoltage', Keys.packVoltage);
    _reading(s, 'DCCurrent', Keys.packCurrent);
    _reading(s, 'BatBdiPercentage', Keys.packSocPct);
    _reading(s, 'MotorCurrent', Keys.ctrlMotorCurrent);
    _reading(s, 'KSIVoltage', Keys.ctrlKsiVoltage);
    _reading(s, 'CtrlPwrVoltage', Keys.ctrlSupplyVoltage);
    _reading(s, 'IGBTTemperature', Keys.ctrlIgbtTempC);
    _reading(s, 'MotorTemperature', Keys.ctrlMotorTempC);
    _reading(s, 'BoardTemperature', Keys.ctrlBoardTempC);
    _reading(s, 'TotalMeater', Keys.ctrlOdometerKm);
    _reading(s, 'OperatingTime', Keys.ctrlOperatingHours);
    _reading(s, 'ActiveFault', Keys.ctrlActiveFaultCode);

    final derived = s.speedFromRpmKmh;
    if (derived != null) {
      _put(Keys.speedFromRpmMph, derived / _kmhPerMph, s.time);
    }

    // Gear from the direction inputs.
    final fwd = s['FwdDI'], rev = s['RevDI'];
    if (fwd?.value != null && rev?.value != null) {
      final gear = fwd!.value == 1
          ? 'F'
          : rev!.value == 1
              ? 'R'
              : 'N';
      _put(Keys.gear, gear, s.time, fresh: fwd.isFresh && rev!.isFresh);
    }

    // Brake input, only where the table shows it.
    final brake = s['BrakeDI'];
    if (_brakeShown == true && brake?.value != null) {
      _put(Keys.brakeInput, brake!.value == 1, s.time, fresh: brake.isFresh);
    }

    // Pack power (draw positive, regen negative).
    final v = s['DCVoltage'], a = s['DCCurrent'];
    if (v?.value != null && a?.value != null) {
      _put(Keys.powerKw, v!.value! * a!.value! / 1000, s.time,
          fresh: v.isFresh && a.isFresh);
    }

    // Limit chip.
    final packV = _fresh(s, 'DCVoltage');
    if (packV != null) {
      _put(Keys.ctrlUvDeratePct, underVoltageDeratePct(packV, limits), s.time);
    }
    final inputs = LimitInputs(
      motorRpm: _fresh(s, 'MotorSpeed'),
      motorCurrentA: _fresh(s, 'MotorCurrent'),
      packVoltage: packV,
      packCurrentA: _fresh(s, 'DCCurrent'),
      throttlePct: _fresh(s, 'ThroOpening'),
      igbtTempC: _fresh(s, 'IGBTTemperature'),
      motorTempC: _fresh(s, 'MotorTemperature'),
      activeAlarmCodes: {for (final x in _alarms) x.code},
    );
    final raw = analyzeLimit(inputs, limits).reason;
    final shown = _limitFilter.update(raw, s.time);
    // Without fresh fast values the chip cannot be trusted: stale.
    final trusted = inputs.throttlePct != null && inputs.motorRpm != null;
    _writer.publish(Signal(
        key: Keys.ctrlLimitReason,
        value: shown?.label(limits),
        quality: trusted ? mode.quality : SignalQuality.stale,
        timestamp: s.time,
        source: 'derived.limit'));
  }

  Future<void> close() async {
    stop();
    try {
      await _controller.close();
    } on Object {
      // Already closed.
    }
    _linkState('off');
  }
}
