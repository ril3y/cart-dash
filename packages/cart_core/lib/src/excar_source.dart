import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:excar_driver/excar_driver.dart';
import 'package:excar_protocol/excar_protocol.dart';
import 'package:excar_protocol/tuning_write.dart';
import 'package:excar_tables/excar_tables.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

import 'drive_modes.dart';
import 'launch_capture.dart';
import 'source_mode.dart';

const double _kmhPerMph = 1.609344;

/// Runs the read-only EXCAR controller (any [SerialLink]: simulated, replay,
/// TCP bridge, or later the real cable) and mirrors it onto the bus:
/// drive.*, pack.*, ctrl.*, fault.*, plus the derived `ctrl.limit_reason`.
/// `drive.park_brake` / `drive.brake_pedal` come from the active input map
/// ([inputMap]: the cart profile's inputs when the controller is the one the
/// profile names, else the vendor default), and only for inputs the map
/// says this cart senses; `ctrl.input_map`
/// names the map and `ctrl.inputs_verified` lists the inputs it has checked
/// on a real cart (the UI shows only those).
///
/// `pack.voltage` (and the power, sag and derate figures made from it) is
/// held back for [wakeSettle] after each [connect], and never published
/// outside [nominalPackV] ±30 % (without a nominal: unless it agrees with
/// the cycle before). The first reading after the controller wakes can be
/// 35-46 V on a pack that rests at 50 V (2026-11-06).
///
/// Poll plan: the driver's fast lane (~10 Hz) and slow lane (round-robin),
/// plus the active fault/alarm masks (8 bytes each, read twice) every
/// [maskEveryCycles] cycles. Nothing a subscriber does changes this plan.
///
/// Internal to cart_core: never handed out (the link and the controller are
/// private), so nothing outside can issue its own reads.
class ExcarBusSource implements TuningIo {
  ExcarBusSource({
    required SerialLink link,
    required ExcarTableStore tables,
    required BusWriter writer,
    required this.mode,
    this.limits = const LimitSettings(),
    this.maskEveryCycles = 10,
    ExcarControllerConfig controllerConfig = const ExcarControllerConfig(),
    this.pollerConfig = const PollerConfig(),
    this.nominalPackV,
    this.invertPackCurrent = false,
    this.wakeSettle = const Duration(seconds: 3),
    InputMap? cartInputs,
    List<InputMap> defaultInputMaps = const [],
    DateTime Function()? clock,
    Duration Function()? monotonic,
    this.tuningWrites = false,
  })  : _writer = writer,
        _mono = monotonic ?? _stopwatchClock(),
        _cartInputs = cartInputs,
        _defaultMaps = defaultInputMaps,
        _now = clock ?? DateTime.now,
        _controller = ExcarController(link, tables, config: controllerConfig);

  final ExcarController _controller;
  final SourceMode mode;

  /// Controller writes are built into this app (the drive-mode writer;
  /// off by default). Even then only [encodeTuningWrite] frames over a
  /// [TuningWriteLink] can be sent.
  final bool tuningWrites;
  final LimitSettings limits;
  final int maskEveryCycles;
  final PollerConfig pollerConfig;

  /// The cart profile's pack voltage (null: no range check, see the class
  /// doc).
  final double? nominalPackV;

  /// The cart profile's `invertPackCurrent`: this controller's DCCurrent
  /// reads charge as positive. Applied here, once, to `pack.current`,
  /// `drive.power_kw` and the limit check, so every reader sees draw
  /// positive.
  final bool invertPackCurrent;
  final Duration wakeSettle;
  final BusWriter _writer;
  final DateTime Function() _now;
  final _limitFilter = LimitReasonFilter();
  ExcarPoller? _poller;
  ExcarInfo? info;
  int _cycle = 0;
  bool _running = false;
  DateTime? _connectedAt;
  double? _lastVolts;

  /// Sticky: once [stop] is called, [run] never (re)starts polling.
  bool _stopRequested = false;
  final InputMap? _cartInputs;
  final List<InputMap> _defaultMaps;
  InputMapSelection? _selection;
  List<ActiveFault> _faults = const [];
  List<ActiveFault> _alarms = const [];

  String get source => 'excar.${mode.name}';
  bool get isRunning => _running;

  /// Why [connect] last ended `lost` (for the link log).
  Object? lastError;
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

  /// The active input map: the cart profile's inputs when this controller
  /// matches the profile's expected identity, else the vendor default
  /// (null before [connect]).
  InputMapSelection? get inputMap => _selection;

  /// Semantic input -> bus key, for the inputs this source publishes.
  static const Map<String, String> _semantic = {
    'park_brake': Keys.parkBrake,
    'brake_pedal': Keys.brakePedal,
  };

  InputSource? _activeSource(String input) => _selection?.map?.inputs[input];

  ControllerIdentityFacts? get _identity {
    final i = info;
    if (i == null) return null;
    final id = i.identity;
    return ControllerIdentityFacts(
        table: i.table,
        fwId: id.fwId,
        fwVer: id.fwVer,
        configId: id.configId,
        swId: id.swId,
        swVer: id.swVer,
        motId: id.motId);
  }

  void _select() {
    final id = _identity, t = _controller.table;
    if (id == null || t == null) return;
    _selection = selectInputMap(
        cart: _cartInputs, defaults: _defaultMaps, identity: id, table: t);
    final m = _selection!.map;
    final at = _now();
    _put(Keys.ctrlInputMap, m?.id, at);
    _put(
        Keys.ctrlInputsVerified,
        [
          for (final e in m?.sensed ?? const <MapEntry<String, InputSource>>[])
            if (e.value.isVerified) e.key
        ],
        at);
  }

  ExcarPoller _newPoller() =>
      ExcarPoller(_controller, config: _planFor(launch: false), clock: _now);

  PollerConfig _planFor({required bool launch}) {
    final c = pollerConfig.withSlowVars(_selection?.map?.varNames ?? const {});
    if (!launch) return c;
    final park = _activeSource('park_brake');
    return c.withFastVars([
      ...LaunchCapture.extraFastVars,
      if (park != null && park.isVerified) park.varName,
    ]);
  }

  /// Bumped by every connect, loss and stop: an awaited step that started
  /// in an older link generation must not act on the new one.
  int _linkGen = 0;

  // ---- drive-mode tuning I/O (TuningIo; the rules live in DriveModeService)

  /// Motor standstill from every MotorSpeed sample (the poll, tuning
  /// reads, the in-slot check), on the monotonic clock.
  final _still = StandstillTracker();

  /// The poll cycle in progress: when it started (monotonic).
  Duration? _pollStarted;

  void _trackStill(ExcarSnapshot snap) {
    final r = snap['MotorSpeed'];
    final started = _pollStarted;
    if (r == null || !r.isFresh || started == null) {
      _still.reset();
      return;
    }
    // The sample is from somewhere inside this poll cycle.
    _still.note(r.raw, requested: started, done: _mono());
  }

  ControllerKey? _key() {
    final i = info;
    if (i == null) return null;
    final id = i.identity;
    return ControllerKey(
      table: i.table,
      identity: {
        'frameId': id.frameId,
        'configId': id.configId,
        'swId': id.swId,
        'swVer': id.swVer,
        'motId': id.motId,
        'motType': id.motType,
        'fwId': id.fwId,
        'fwVer': id.fwVer,
        'encType': id.encType,
      },
      scales: {
        if (i.scales['RpmScale'] != null) 'RpmScale': i.scales['RpmScale']!,
      },
      board: {
        'protVer': i.board.protVer,
        'cfgFlags': i.board.cfgFlags,
        'dataBusWidth': i.board.dataBusWidth,
      },
    );
  }

  @override
  TuningSession? get session {
    final k = _key();
    if (k == null || _stopRequested) return null;
    return TuningSession(this, _linkGen, k, '$_salt-$_linkGen');
  }

  /// Unpredictable per source (one per connect), so a session token can't
  /// be guessed or carried over from an earlier connection.
  final String _salt = () {
    final r = math.Random.secure();
    return [for (var i = 0; i < 8; i++) r.nextInt(256)]
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
  }();

  bool _current(TuningSession s) =>
      identical(s.owner, this) && s.generation == _linkGen && !_stopRequested;

  @override
  String? writeUnavailable(TuningSession s) {
    if (!tuningWrites) {
      return 'this build is read-only (controller writes are not built in)';
    }
    if (!_current(s)) return 'the controller connection changed';
    if (_controller.link is! TuningWriteLink) return 'the link cannot write';
    final t = _controller.table;
    if (t == null) return 'controller not connected';
    if (t.name != kTuningTable) return 'unsupported controller (${t.name})';
    for (final target in kTuningTargets.values) {
      if (!t.contains(target.name)) return 'no ${target.name} in the table';
      final d = t[target.name];
      if (d.addr != target.addr || d.size != 2 || d.type != 'Word16') {
        return "the controller's table differs at ${target.name}";
      }
    }
    return null;
  }

  /// The interlock signals, in one slot: single reads back to back (each
  /// checksummed; not the repeated-read agreement the tune gets, a trade
  /// for age), decoded with the park-brake and throttle-switch inputs whose
  /// mapping was verified on the cart ("verified" is the mapping, not
  /// independently validated telemetry). [firstRequest] gets the monotonic time of the first request,
  /// for the dispatch-time age check.
  Future<TuningInterlock> _readInterlock(SlotReader read,
      {void Function(Duration)? firstRequest}) async {
    final t = _controller.table!;
    final park = _activeSource('park_brake');
    final sw = _activeSource('throttle_switch');
    final names = <String>{
      'MotorSpeed',
      'ThroOpening',
      'ActiveFault',
      if (t.contains('FwdDI')) 'FwdDI',
      if (t.contains('RevDI')) 'RevDI',
      if (park != null && park.isVerified) park.varName,
      if (sw != null && sw.isVerified) sw.varName,
    };
    final t0 = _mono();
    firstRequest?.call(t0);
    final raw = <String, int>{};
    Duration? motorReq, motorDone;
    for (final b in planBlocks([for (final n in names) t[n]], 43)) {
      final req = _mono();
      final data = await read(b.start, b.size, twice: false);
      final done = _mono();
      _controller.decodeBlock(b, data, raw);
      if (b.vars.any((v) => v.name == 'MotorSpeed')) {
        motorReq = req;
        motorDone = done;
      }
    }
    int i16(int u) => (u & 0xFFFF) >= 0x8000 ? (u & 0xFFFF) - 0x10000 : u;
    final motor = i16(raw['MotorSpeed']!);
    _still.note(motor, requested: motorReq!, done: motorDone!);
    final now = _mono();
    return TuningInterlock(
      motorRpmRaw: motor,
      throttleRaw: i16(raw['ThroOpening']!),
      throttleSwitch:
          sw != null && sw.isVerified ? sw.decode(raw[sw.varName]!) : null,
      parkBrake: park != null && park.isVerified
          ? park.decode(raw[park.varName]!)
          : null,
      activeFault: raw['ActiveFault']!,
      stillFor: _still.stillFor(now),
      stillGap: _still.lastGap,
      sampleAge: now - t0,
      maxAge: pollerConfig.fastPeriod,
      forward: raw['FwdDI'] == null ? null : raw['FwdDI'] != 0,
      reverse: raw['RevDI'] == null ? null : raw['RevDI'] != 0,
    );
  }

  @override
  Future<TuningSnapshot> read(TuningSession s) async {
    if (!_current(s)) {
      throw const TuningSessionLost('the controller connection changed');
    }
    final t = _controller.table!;
    const names = [
      'ThroMap1',
      'ThroMap',
      'SpdRefLowAccTime',
      'FwdSpeedLimit',
      'ThroDeadband',
      'ThroMax',
      'ThroOffset',
      'InterfaceParameterRetain',
    ];
    // Motor speed before and after the (slower, verified) settings read, so
    // the operation's own standstill evidence stays dense.
    final early = await _controller.inSlot(_readInterlock);
    final raw = await _controller
        .readMany([for (final n in names) t[n]], verified: true);
    final il = await _controller.inSlot(_readInterlock);
    if (!_current(s)) {
      throw const TuningSessionLost('the controller connection changed');
    }
    int i16(String n) {
      final u = raw[n]! & 0xFFFF;
      return u >= 0x8000 ? u - 0x10000 : u;
    }

    return TuningSnapshot(
      session: s,
      vector: TuningVector(
        map1: i16('ThroMap1'),
        map: i16('ThroMap'),
        lowAcc: i16('SpdRefLowAccTime'),
        fwdLimit: i16('FwdSpeedLimit'),
      ),
      calibration: TuningCalibration(
          deadband: i16('ThroDeadband'),
          max: i16('ThroMax'),
          offset: i16('ThroOffset')),
      retain: raw['InterfaceParameterRetain']!,
      interlock: il,
      earlier: [early],
    );
  }

  @override
  Future<TuningWriteOutcome> write(TuningSession s, TuningParam p, int raw,
          {required String? Function(TuningInterlock) guard}) =>
      _writeTarget(s, p.varName, raw, guard);

  @override
  Future<TuningWriteOutcome> writeCalibration(
          TuningSession s, CalibrationParam p, int raw,
          {required String? Function(TuningInterlock) guard}) =>
      _writeTarget(s, p.varName, raw, guard);

  /// One guarded write of [raw] to the target named [varName] (one of
  /// [kTuningTargets]; anything else is refused before a frame is built).
  Future<TuningWriteOutcome> _writeTarget(TuningSession s, String varName,
      int raw, String? Function(TuningInterlock) guard) async {
    if (!_current(s)) {
      return const TuningWriteOutcome(TuningWriteResult.sessionLost);
    }
    final target = kTuningTargets[varName];
    if (target == null) {
      return const TuningWriteOutcome.notSent('no write target');
    }
    final TuningWriteFrame frame;
    try {
      frame = encodeTuningWrite(target, raw);
    } on TuningWriteRefused catch (e) {
      return TuningWriteOutcome.notSent('$e');
    }
    Duration? sampled;
    try {
      final r = await _controller.writeTuning(frame, beforeSend: (read) async {
        if (!_current(s)) throw const _SessionGone();
        final il = await _readInterlock(read, firstRequest: (t) => sampled = t);
        final refusal = guard(il);
        if (refusal != null) throw _Interlocked(refusal);
      }, dispatchCheck: () {
        // Synchronous, right before the frame: still this session, and the
        // samples still younger than one poll cycle.
        final t = sampled;
        return _current(s) &&
            t != null &&
            _mono() - t <= pollerConfig.fastPeriod;
      });
      if (r.ok) return const TuningWriteOutcome(TuningWriteResult.ok);
      if (r.isInvCmd) {
        return const TuningWriteOutcome(TuningWriteResult.refused);
      }
      return TuningWriteOutcome(
          TuningWriteResult.unknown, 'status 0x${r.status.toRadixString(16)}');
    } on _Interlocked catch (e) {
      return TuningWriteOutcome(TuningWriteResult.interlocked, e.reason);
    } on _SessionGone {
      return const TuningWriteOutcome(TuningWriteResult.sessionLost);
    } on ExcarWriteNotDispatched {
      return _current(s)
          ? const TuningWriteOutcome(TuningWriteResult.interlocked,
              'the interlock samples aged past one poll cycle before dispatch')
          : const TuningWriteOutcome(TuningWriteResult.sessionLost);
    } on ExcarWriteOutcomeUnknown catch (e) {
      return TuningWriteOutcome(TuningWriteResult.unknown, '${e.cause}');
    } on ExcarWriteUnavailable catch (e) {
      return TuningWriteOutcome.notSent(e.message);
    } on Object catch (e) {
      // A failure in the pre-send reads: nothing was sent.
      return TuningWriteOutcome(
          TuningWriteResult.interlocked, 'interlock read failed ($e)');
    }
  }

  // ---- launch capture (read only; see LaunchCapture) ---------------------

  /// The sink of the running capture (null: none running).
  LaunchCaptureSink? _capture;

  /// Monotonic time for captures (a stopwatch; injectable for tests).
  final Duration Function() _mono;
  Duration _captureStart = Duration.zero;

  static Duration Function() _stopwatchClock() {
    final sw = Stopwatch()..start();
    return () => sw.elapsed;
  }

  int get _captureMs => (_mono() - _captureStart).inMilliseconds;
  int _captureRecords = 0;
  DateTime? _nextCaptureCheck;
  Map<String, int> _captureLinkStart = const {};

  /// The previous complete step, poll to record (masks, publishing and the
  /// sink's own write included), for the next record.
  int? _lastStepMs;

  /// How often an idle source asks the sink whether a capture is wanted.
  static const Duration captureCheckEvery = Duration(seconds: 1);

  bool get capturing => _capture != null;

  /// At a cycle boundary: starts a capture the sink asks for (header first,
  /// then the launch poll plan).
  Future<void> _maybeStartCapture() async {
    final sink = LaunchCapture.sink;
    if (sink == null || _capture != null) return;
    final now = _now();
    final next = _nextCaptureCheck;
    if (next != null && now.isBefore(next)) return;
    _nextCaptureCheck = now.add(captureCheckEvery);
    if (!sink.requested) return;
    final gen = _linkGen;
    final header = await _captureHeader();
    // The header read awaited I/O: start only if nothing changed meanwhile
    // (no stop, loss or reconnect, the same sink). The request is not
    // consumed otherwise.
    final poller = _poller;
    if (_stopRequested ||
        gen != _linkGen ||
        poller == null ||
        !identical(LaunchCapture.sink, sink)) {
      return;
    }
    if (!sink.begin(header)) return;
    _capture = sink;
    _captureRecords = 0;
    _lastStepMs = null;
    _captureLinkStart = _controller.stats.toJson();
    _captureStart = _mono();
    poller.reconfigure(_planFor(launch: true));
  }

  /// Ends the running capture and goes back to the normal poll plan (at a
  /// cycle boundary; no reconnect). [replan] false when the poller is being
  /// replaced or dropped anyway.
  void _endCapture(String reason, {bool replan = true}) {
    final sink = _capture;
    if (sink == null) return;
    _capture = null;
    final ms = _captureMs;
    if (replan) _poller?.reconfigure(_planFor(launch: false));
    final link = _controller.stats.toJson();
    sink.end(reason, {
      'records': _captureRecords,
      'ms': ms,
      // Link counters over this capture (deltas, not lifetime totals).
      'link': {
        for (final e in link.entries)
          e.key: e.value - (_captureLinkStart[e.key] ?? 0),
      },
    });
  }

  Future<Map<String, Object?>> _captureHeader() async {
    final sw = Stopwatch()..start();
    final i = info, t = _controller.table;
    final units = <String, String?>{
      for (final n in LaunchCapture.vars)
        if (t != null && t.contains(n)) n: t[n].unit,
    };
    Object? params;
    if (t != null) {
      final defs = [
        for (final n in LaunchCapture.headerParams)
          if (t.contains(n)) t[n]
      ];
      try {
        final raw = await _controller.readMany(defs, verified: true);
        params = {
          for (final d in defs)
            if (raw[d.name] != null)
              d.name: {
                'raw': raw[d.name],
                'value': _scaledOrNull(d, raw[d.name]!),
                'unit': d.unit,
              },
        };
      } on Object catch (e) {
        params = 'unread: $e';
      }
    }
    final id = i?.identity;
    return {
      'format': LaunchCapture.format,
      'started': _now().toIso8601String(),
      'source': source,
      'table': i?.table,
      'identity': id == null
          ? null
          : {
              'frameId': id.frameId,
              'configId': id.configId,
              'swId': id.swId,
              'swVer': id.swVer,
              'motId': id.motId,
              'motType': id.motType,
              'fwId': id.fwId,
              'fwVer': id.fwVer,
              'encType': id.encType,
            },
      'scales': {...?i?.scales},
      'vars': LaunchCapture.vars,
      'units': units,
      'fastPeriodMs': pollerConfig.fastPeriod.inMilliseconds,
      // DCCurrent in records is the controller's own sign; the dashboard's
      // pack.current applies this inversion (and holds voltage back for
      // wakeSettle after a connect). Records are before all of that.
      'invertPackCurrent': invertPackCurrent,
      'nominalPackV': nominalPackV,
      'params': params,
      // Normal polling paused for this read (verified, bulk lane).
      'headerReadMs': sw.elapsedMilliseconds,
      // Read ages bracket the host's memory-read transaction (request to
      // reply), not the controller's own sampling instant.
      'ages': 'host read request/complete, ms before t',
    };
  }

  num? _scaledOrNull(VarDef d, int raw) {
    try {
      return d.scaled(raw, _controller.scales);
    } on Object {
      return null;
    }
  }

  /// Fault and alarm history + counters (bulk lane, read twice).
  Future<ExcarFaults> readFaults() => _controller.readFaults();
  List<ActiveFault> get activeFaults => _faults;
  List<ActiveFault> get activeAlarms => _alarms;

  void _linkState(String state) => _writer.put(Keys.ctrlLink, state,
      quality: mode.quality, source: source, at: _now());

  /// GETINFO, identity, table, scales, pointers. False (and `ctrl.link` =
  /// `off`, controller values stale) when the controller does not answer:
  /// the cable is there but the key is off. [announce] false skips the
  /// `connecting` state (a retry while already `off`).
  Future<bool> connect({bool announce = true}) async {
    if (announce) _linkState('connecting');
    try {
      info = await _controller.connect();
    } on ExcarNoTargetException {
      _writer.markStale(source: source);
      _linkState('off');
      return false;
    } on ExcarTransactionException catch (e) {
      lastError = e;
      _linkState('lost');
      return false;
    } on ExcarProtocolException catch (e) {
      lastError = e;
      _linkState('lost');
      return false;
    }
    _select();
    _linkGen++;
    _endCapture('reconnected', replan: false);
    _poller = _newPoller();
    _cycle = 0;
    _connectedAt = _now();
    _lastVolts = null;
    _linkState('connected');
    return true;
  }

  /// One poll cycle, published to the bus. Public for deterministic tests.
  Future<ExcarSnapshot> step() async {
    if (_poller == null) throw StateError('connect() first');
    await _maybeStartCapture();
    final p = _poller!;
    final stepStart = _pollStarted = _mono();
    final snap = await p.pollOnce();
    final cycleMs = (_mono() - stepStart).inMilliseconds;
    // The capture's monotonic anchor, taken with the snapshot (before the
    // mask reads below), so `m` and the read ages refer to the same instant.
    final monoMs = _captureMs;
    if (maskEveryCycles > 0 && _cycle % maskEveryCycles == 0) {
      await _readMasks();
    }
    _cycle++;
    _publish(snap);
    _trackStill(snap);
    final capture = _capture;
    if (capture != null) {
      if (!identical(capture, LaunchCapture.sink)) {
        _endCapture('sink removed');
      } else {
        _captureRecords++;
        final keep = capture.record(LaunchCapture.recordOf(snap,
            monoMs: monoMs,
            cycleMs: cycleMs,
            prevStepMs: _lastStepMs,
            deliveryMs: _captureMs - monoMs,
            inputs: _captureInputs(snap)));
        _lastStepMs = (_mono() - stepStart).inMilliseconds;
        if (!keep) _endCapture(capture.stopReason ?? 'sink ended');
      }
    }
    return snap;
  }

  /// The verified park brake input, decoded from a fresh reading:
  /// `{'park_brake': [on, raw, updatedAge]}`; empty when it isn't.
  Map<String, Object?> _captureInputs(ExcarSnapshot snap) {
    final park = _activeSource('park_brake');
    if (park == null || !park.isVerified) return const {};
    final r = snap[park.varName];
    final raw = r?.raw, at = r?.updatedAt;
    if (r == null || !r.isFresh || raw == null || at == null) return const {};
    return {
      'park_brake': [
        park.decode(raw),
        raw,
        snap.time.difference(at).inMilliseconds
      ],
    };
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
    _linkGen++;
    _endCapture('stopped', replan: false);
  }

  void _lost() {
    _linkGen++;
    _still.reset();
    _endCapture('link lost', replan: false);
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

  /// Whether this cycle's `DCVoltage` may be published (see the class doc).
  bool _voltsOk(ExcarSnapshot s) {
    final v = s['DCVoltage']?.value?.toDouble();
    final last = _lastVolts;
    _lastVolts = v;
    final at = _connectedAt;
    if (v == null || (at != null && _now().difference(at) < wakeSettle)) {
      return false;
    }
    final n = nominalPackV;
    if (n != null) return (v - n).abs() <= n * .3;
    return last != null && (v - last).abs() <= v * .1;
  }

  num _sign(num v) => invertPackCurrent ? -v : v;

  void _publish(ExcarSnapshot s) {
    final voltsOk = _voltsOk(s);
    _reading(s, 'VehSpeedKmh', Keys.speedKmh);
    _reading(s, 'VehSpeedKmh', Keys.speedMph, (v) => v / _kmhPerMph);
    _reading(s, 'MotorSpeed', Keys.motorRpm);
    _reading(s, 'ThroOpening', Keys.throttlePct);
    if (voltsOk) _reading(s, 'DCVoltage', Keys.packVoltage);
    _reading(s, 'DCCurrent', Keys.packCurrent, _sign);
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

    // Park brake / brake pedal, from the active input map: only inputs it
    // says this cart senses, decoded from the raw value.
    for (final e in _semantic.entries) {
      final src = _activeSource(e.key);
      final r = src == null ? null : s[src.varName];
      if (r?.raw != null) {
        _put(e.value, src!.decode(r!.raw!), r.updatedAt ?? s.time,
            fresh: r.isFresh);
      }
    }

    // Pack power (draw positive, regen negative).
    final v = s['DCVoltage'], a = s['DCCurrent'];
    if (voltsOk && v?.value != null && a?.value != null) {
      _put(Keys.powerKw, v!.value! * _sign(a!.value!) / 1000, s.time,
          fresh: v.isFresh && a.isFresh);
    }

    // Limit chip.
    final packV = voltsOk ? _fresh(s, 'DCVoltage') : null;
    if (packV != null) {
      _put(Keys.ctrlUvDeratePct, underVoltageDeratePct(packV, limits), s.time);
    }
    final amps = _fresh(s, 'DCCurrent');
    final inputs = LimitInputs(
      motorRpm: _fresh(s, 'MotorSpeed'),
      motorCurrentA: _fresh(s, 'MotorCurrent'),
      packVoltage: packV,
      packCurrentA: amps == null ? null : _sign(amps).toDouble(),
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

class _Interlocked implements Exception {
  const _Interlocked(this.reason);
  final String reason;
}

class _SessionGone implements Exception {
  const _SessionGone();
}
