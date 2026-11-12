import 'dart:async';
import 'dart:convert';

import 'package:bm2_client/bm2_client.dart' show CommandError, CommandLane;
import 'package:vehicle_bus/vehicle_bus.dart';

import 'accessory_map.dart';
import 'console_guard.dart';
import 'mesh_node_session.dart';
import 'motion.dart';
import 'ports.dart';

/// What the accessory service needs from the box around it: the session,
/// whether writes are allowed, and why not.
abstract interface class RelayBoxGate {
  MeshNodeSession? get session;

  /// The box is READY, bound, not yielded: commands may go.
  bool get canCommand;

  /// Why not, in words for a tile ("Relay box offline", ...).
  String? get offlineReason;

  /// Roles the attached box declares.
  Set<String> get boxRoles;
}

/// Where the last-on set is kept between drives (for opt-in restore at
/// key-on).
abstract interface class LastOnStore {
  Set<String> get lastOn;
  void setLastOn(Set<String> ids);
}

class _Channel {
  _Channel(this.id);
  final String id;
  bool? on;
  DateTime? readAt;
  String src = 'unknown';
  int busy = 0;
  final List<DateTime> writes = [];
  bool pressHeld = false;
  DateTime? onSince;
  bool reasserted = false;
  String? chip;
  DateTime? chipAt;
}

final class _Hold implements AccessoryHold {
  _Hold(this.id, this.on, this.startedAt, this.owner);
  @override
  final String id;
  @override
  final bool on;
  final DateTime startedAt;
  final Object owner;
  bool released = false;
}

class _Watch implements AccessoryWatch {
  _Watch(this._service);
  final AccessoryService _service;
  bool _open = true;
  @override
  void cancel() {
    if (!_open) return;
    _open = false;
    _service._watchers--;
    _service._schedulePoll();
  }
}

/// Accessory control over the relay box (docs/specs/relay-box-and-mesh-
/// integration.md §3, §6.2-6.4): the [AccessoryCommandPort] behind the
/// Lighting app, the readback poll, the momentary dead-man watchdog, the
/// lock-while-moving re-assert and the opt-in restore. Publishes
/// `accessory.*`.
///
/// The box's readback (the GPIO level) is the only truth: every write is
/// absolute and followed by a read, and nothing is written at READY unless
/// a channel's restore policy asks for it.
class AccessoryService implements AccessoryCommandPort {
  AccessoryService({
    required RelayBoxGate box,
    required ConsoleGuard guard,
    required BusWriter writer,
    required AccessoryMap Function() map,
    required MotionRule motion,
    required LastOnStore store,
    required SignalQuality quality,
    required DateTime Function() clock,
    this.pendingTimeout = const Duration(seconds: 1),
    bool Function()? illStillOn,
  })  : _illStillOn = illStillOn ?? (() => false),
        _box = box,
        _guard = guard,
        _writer = writer,
        _map = map,
        _motion = motion,
        _store = store,
        _quality = quality,
        _now = clock;

  final RelayBoxGate _box;
  final ConsoleGuard _guard;
  final BusWriter _writer;
  final AccessoryMap Function() _map;
  final MotionRule _motion;
  final LastOnStore _store;
  final SignalQuality _quality;
  final DateTime Function() _now;

  /// The head unit's ILL input still reads the headlights on.
  final bool Function() _illStillOn;

  /// "Pending" lasts at most this long before "Didn't switch" (spec §6.2).
  final Duration pendingTimeout;

  /// Readback poll: while Lighting or Home is on screen ...
  static const Duration fastPoll = Duration(seconds: 2);

  /// ... and otherwise.
  static const Duration slowPoll = Duration(seconds: 5);

  /// A box back within this counts as a restart, not a key-on (spec §6.4).
  static const Duration restartWindow = Duration(seconds: 30);

  /// At most this many writes per second per channel.
  static const int maxWritesPerSecond = 4;

  /// Chips show this long.
  static const Duration chipFor = Duration(seconds: 4);

  @override
  Duration get holdTime => const Duration(milliseconds: 800);

  static const String source = 'relay.box';

  final Map<String, _Channel> _channels = {};
  final _changes = StreamController<void>.broadcast(sync: true);
  final _toasts = StreamController<String>.broadcast(sync: true);
  Timer? _pollTimer;
  int _watchers = 0;
  bool _polling = false;
  bool _started = false;
  bool _firstReady = true;
  DateTime? _lostAt;
  Set<String> _wasOn = {};
  final List<String> _restorable = [];

  @override
  Stream<void> get changes => _changes.stream;
  @override
  Stream<String> get toasts => _toasts.stream;

  @override
  List<AccessoryConfig> get accessories => [
        // Sensed lights are never tiles (a status-bar telltale only).
        for (final a in _map().accessories)
          if (a.provider is! SensedInput) a
      ];

  _Channel _ch(String id) => _channels.putIfAbsent(id, () => _Channel(id));

  void start() {
    _started = true;
    _wasOn = {..._store.lastOn};
  }

  Future<void> stop() async {
    _started = false;
    _pollTimer?.cancel();
    // Not awaited: a closed broadcast controller's done future can park a
    // fake-async test (see NodeSession.disconnect).
    unawaited(_changes.close());
    unawaited(_toasts.close());
  }

  void _changed() {
    if (!_changes.isClosed) _changes.add(null);
  }

  // ---- box lifecycle (called by RelayBox) --------------------------------

  /// The box is READY and bound: read every channel, adopt what it says,
  /// apply the restore policy, start polling. Writes nothing unless a
  /// channel opted in to restore.
  Future<void> onReady() async {
    if (!_started) return;
    final keyOn = _firstReady;
    _firstReady = false;
    final lostAt = _lostAt;
    final outage = lostAt == null ? null : _now().difference(lostAt);
    _lostAt = null;
    // Adopt what the box says now, silently: a reconnect is not a remote
    // change (and a restarted box reads all-off).
    for (final c in _channels.values) {
      c
        ..busy = 0
        ..pressHeld = false
        ..on = null
        ..onSince = null;
    }
    await _readAll(CommandLane.user);
    if (!_box.canCommand) return;
    final lost = [
      for (final id in _wasOn)
        if (_map()[id] case final a?
            when a.kind == AccessoryKind.latching && _ch(id).on == false)
          id,
    ];
    final restartOnly = !keyOn && outage != null && outage <= restartWindow;
    final auto = [
      for (final id in lost)
        if (switch (_map()[id]!.restore) {
          RestorePolicy.never => false,
          RestorePolicy.afterBoxRestart => restartOnly,
          RestorePolicy.afterBoxRestartAndKeyOn => true,
        })
          id,
    ];
    _restorable
      ..clear()
      ..addAll(lost.where((id) => !auto.contains(id)));
    for (final id in auto) {
      final r = await _write(id, on: true);
      if (r.ok) _toast('Restored: ${_map()[id]!.label}');
    }
    _saveWasOn();
    _changed();
    _schedulePoll();
  }

  /// The link dropped (detach, box restart, yield): tiles go stale with
  /// their last state; the time is kept for the restore rule.
  void onLost() {
    _lostAt ??= _now();
    _pollTimer?.cancel();
    _pollTimer = null;
    _writer.markStale(source: source);
    _changed();
  }

  /// A phone left the box's console: re-read every channel and adopt.
  Future<void> onResumed() async {
    await _readAll(CommandLane.user);
    _schedulePoll();
  }

  // ---- polling -----------------------------------------------------------

  @override
  AccessoryWatch watch() {
    _watchers++;
    _schedulePoll();
    return _Watch(this);
  }

  void _schedulePoll() {
    _pollTimer?.cancel();
    _pollTimer = null;
    if (!_started || !_box.canCommand) return;
    _pollTimer = Timer.periodic(
        _watchers > 0 ? fastPoll : slowPoll, (_) => unawaited(_poll()));
  }

  Future<void> _poll() async {
    if (_polling || !_box.canCommand) return;
    _polling = true;
    try {
      await _readAll(CommandLane.poll);
      _watchdog();
    } finally {
      _polling = false;
    }
  }

  Future<void> _readAll(CommandLane lane) async {
    for (final a in _map().accessories) {
      final role = a.role;
      if (role == null || !_box.boxRoles.contains(role)) continue;
      final c = _ch(a.id);
      if (lane == CommandLane.poll && c.busy > 0) continue;
      final v = await _read(a, lane);
      if (v == null) return; // the link went; onLost handles the rest
      // A command of ours may have started while this read was queued.
      _adopt(a, v, own: lane == CommandLane.poll && c.busy > 0);
    }
  }

  /// Reads [a]'s pin; null when the link is gone or the reply is not the
  /// JSON shape.
  Future<int?> _read(AccessoryConfig a, CommandLane lane) async {
    try {
      final r = await _box.session!.run(_guard.gpioRead(a.role!), lane: lane);
      for (final l in r.lines) {
        final t = l.trim();
        if (!t.startsWith('{')) continue;
        final j = jsonDecode(t);
        if (j is Map<String, Object?> && j['role'] == a.role) {
          final v = j['value'];
          if (v is num) return v.toInt();
        }
      }
      return null;
    } on SessionNotReady {
      return null;
    } on CommandError {
      return null;
    } on FormatException {
      return null;
    }
  }

  /// Publishes a readback. [own]: the change is ours (a write in flight).
  void _adopt(AccessoryConfig a, int level, {required bool own}) {
    final c = _ch(a.id);
    final on = a.activeLow ? level == 0 : level == 1;
    final prev = c.on;
    final now = _now();
    c.on = on;
    c.readAt = now;
    if (prev != null && prev != on && !own && c.busy == 0) {
      c.src = 'remote';
      _chip(c, 'Changed remotely');
      if (!on) _wasOn.remove(a.id);
      _lockWhileMoving(a, c);
    } else if (own) {
      c.src = 'self';
    }
    if (on) {
      c.onSince ??= now;
      _restorable.remove(a.id);
      if (a.kind == AccessoryKind.latching) _wasOn.add(a.id);
    } else {
      c.onSince = null;
    }
    _writer
      ..put(Keys.accessory(a.id), on,
          quality: _quality, source: source, at: now)
      ..put(Keys.accessorySource(a.id), c.src,
          quality: _quality, source: source, at: now);
    _saveWasOn();
  }

  void _saveWasOn() {
    final s = {..._wasOn};
    if (s.length != _store.lastOn.length || !s.containsAll(_store.lastOn)) {
      _store.setLastOn(s);
    }
  }

  /// A remote turned a lock-while-moving channel off while moving: turn it
  /// back on, once per drive; after that only warn (spec §6.4).
  void _lockWhileMoving(AccessoryConfig a, _Channel c) {
    if (!a.lockWhileMoving) return;
    if (_motion.parked) {
      c.reasserted = false;
      return;
    }
    if (c.on ?? true) return;
    if (c.reasserted) {
      _chip(c, 'Turned off remotely while driving');
      return;
    }
    c.reasserted = true;
    _chip(c, 'Kept on while driving (remote off)');
    unawaited(_write(a.id, on: true).then((r) {
      if (r.ok) _chip(c, 'Kept on while driving (remote off)');
    }));
  }

  /// A momentary channel held on past `maxOn` without a press of ours
  /// (a remote `WRITE 1` has no cap): write 0 (spec §6.3).
  void _watchdog() {
    final now = _now();
    for (final a in _map().accessories) {
      if (a.kind != AccessoryKind.momentary) continue;
      final c = _ch(a.id);
      final since = c.onSince;
      if (c.on != true || c.pressHeld || since == null) continue;
      if (now.difference(since) <= a.maxOn) continue;
      _chip(c, 'Turned off: held on remotely');
      _toast('${a.label} turned off: held on remotely');
      unawaited(_write(a.id, on: false));
    }
  }

  void _chip(_Channel c, String text) {
    c.chip = text;
    c.chipAt = _now();
    _changed();
  }

  void _toast(String text) {
    if (!_toasts.isClosed) _toasts.add(text);
  }

  // ---- the port ----------------------------------------------------------

  @override
  String? chip(String id) {
    final c = _channels[id];
    final at = c?.chipAt;
    if (c == null || at == null) return null;
    return _now().difference(at) <= chipFor ? c.chip : null;
  }

  @override
  String? unavailableReason(String id) {
    final a = _map()[id];
    if (a == null) return 'Not set up';
    final role = a.role;
    if (role == null) {
      return 'Not supported yet';
    }
    final off = _box.offlineReason;
    if (off != null) return off;
    if (!_box.boxRoles.contains(role)) return '$role is not on this box';
    return null;
  }

  @override
  bool needsHold(String id, {required bool on}) {
    final a = _map()[id];
    if (a == null) return false;
    if (a.tier == AccessoryTier.guarded && a.kind != AccessoryKind.momentary) {
      return true;
    }
    return a.lockWhileMoving && !on && _motion.moving;
  }

  @override
  String? blockedReason(String id,
      {required bool on, AccessorySurface from = AccessorySurface.app}) {
    final why = unavailableReason(id);
    if (why != null) return why;
    final a = _map()[id]!;
    if (from == AccessorySurface.homeWidget &&
        a.tier == AccessoryTier.guarded) {
      return 'Open Lighting to use ${a.label}';
    }
    final c = _ch(id);
    final now = _now();
    c.writes.removeWhere((t) => now.difference(t) > const Duration(seconds: 1));
    if (c.writes.length >= maxWritesPerSecond) return 'Too fast';
    return null;
  }

  @override
  Future<AccessoryResult> set(String id,
      {required bool on, AccessorySurface from = AccessorySurface.app}) async {
    final why = blockedReason(id, on: on, from: from);
    if (why != null) return AccessoryResult(AccessoryOutcome.refused, why);
    final a = _map()[id]!;
    if (a.kind == AccessoryKind.momentary) {
      return const AccessoryResult(AccessoryOutcome.refused, 'Hold to sound');
    }
    if (needsHold(id, on: on)) {
      return AccessoryResult(AccessoryOutcome.refused,
          on || !_motion.moving ? 'Hold to confirm' : 'Hold to turn off');
    }
    return _write(id, on: on);
  }

  @override
  AccessoryHold beginHold(String id, {required bool on}) =>
      _Hold(id, on, _now(), this);

  @override
  Future<AccessoryResult> releaseHold(AccessoryHold hold) async {
    if (hold is! _Hold || !identical(hold.owner, this) || hold.released) {
      return const AccessoryResult(
          AccessoryOutcome.refused, 'Hold was not started here');
    }
    hold.released = true;
    final held = _now().difference(hold.startedAt);
    if (held < holdTime) {
      return const AccessoryResult(AccessoryOutcome.refused, 'Hold to confirm');
    }
    if (hold.id == kAllLightsOff) {
      final why = allLightsOffBlocked;
      if (why != null) return AccessoryResult(AccessoryOutcome.refused, why);
      return _allOff();
    }
    final why = blockedReason(hold.id, on: hold.on);
    if (why != null) return AccessoryResult(AccessoryOutcome.refused, why);
    if (_map()[hold.id]!.kind == AccessoryKind.momentary) {
      return const AccessoryResult(AccessoryOutcome.refused, 'Hold to sound');
    }
    return _write(hold.id, on: hold.on);
  }

  /// Write then read, with the Pending timeout (spec §6.2).
  Future<AccessoryResult> _write(String id, {required bool on}) async {
    final a = _map()[id];
    if (a == null || a.role == null || !_box.canCommand) {
      return AccessoryResult(
          AccessoryOutcome.refused, _box.offlineReason ?? 'Not set up');
    }
    final c = _ch(id);
    c.writes.add(_now());
    c.busy++;
    final done = Completer<AccessoryResult>();
    final timer = Timer(pendingTimeout, () {
      if (!done.isCompleted) {
        done.complete(const AccessoryResult(
            AccessoryOutcome.notConfirmed, "Didn't switch, tap to retry"));
      }
    });
    unawaited(() async {
      AccessoryResult r;
      try {
        final level = a.activeLow ? !on : on;
        await _box.session!.run(_guard.gpioWrite(id, level: level));
        final v = await _read(a, CommandLane.user);
        if (v == null) {
          r = const AccessoryResult(
              AccessoryOutcome.interrupted, 'Relay box went offline');
        } else {
          _adopt(a, v, own: true);
          r = c.on == on
              ? const AccessoryResult(AccessoryOutcome.confirmed)
              : const AccessoryResult(
                  AccessoryOutcome.notConfirmed, "Didn't switch, tap to retry");
          if (r.ok && !on) _wasOn.remove(id);
          _saveWasOn();
        }
      } on SessionNotReady catch (e) {
        r = AccessoryResult(AccessoryOutcome.refused, e.reason);
      } on CommandError {
        r = const AccessoryResult(
            AccessoryOutcome.interrupted, 'Relay box went offline');
      } on ConsoleRefused catch (e) {
        r = AccessoryResult(AccessoryOutcome.refused, e.reason);
      } finally {
        c.busy--;
      }
      timer.cancel();
      if (!done.isCompleted) done.complete(r);
    }());
    return done.future;
  }

  @override
  Future<AccessoryResult> press(String id,
      {AccessorySurface from = AccessorySurface.app}) async {
    final why = blockedReason(id, on: true, from: from);
    if (why != null) return AccessoryResult(AccessoryOutcome.refused, why);
    final a = _map()[id]!;
    if (a.kind != AccessoryKind.momentary) {
      return const AccessoryResult(AccessoryOutcome.refused, 'Not momentary');
    }
    final c = _ch(id);
    c.pressHeld = true;
    c.busy++;
    try {
      final session = _box.session!;
      // Pulse only from 0: the console pulse reverts to the level it read.
      if (c.on ?? false) {
        await session.run(_guard.gpioWrite(id, level: a.activeLow));
      }
      var reply = await session.run(_guard.gpioPulse(id));
      if (_pinBusy(reply.lines)) {
        // A release that never landed left a timer armed: write 0 (which
        // cancels it), then pulse again. Never `write 1`: that would
        // remove the dead-man cap.
        await session.run(_guard.gpioWrite(id, level: a.activeLow));
        reply = await session.run(_guard.gpioPulse(id));
      }
      if (!reply.lines.any((l) => l.contains('->'))) {
        c.pressHeld = false;
        return AccessoryResult(AccessoryOutcome.notConfirmed,
            reply.lines.isEmpty ? "Didn't sound" : reply.lines.first);
      }
      _adopt(a, a.activeLow ? 0 : 1, own: true);
      return const AccessoryResult(AccessoryOutcome.confirmed);
    } on SessionNotReady catch (e) {
      c.pressHeld = false;
      return AccessoryResult(AccessoryOutcome.refused, e.reason);
    } on CommandError {
      c.pressHeld = false;
      return const AccessoryResult(
          AccessoryOutcome.interrupted, 'Relay box went offline');
    } finally {
      c.busy--;
    }
  }

  static bool _pinBusy(List<String> lines) =>
      lines.any((l) => l.startsWith('Pulse already active'));

  @override
  Future<void> release(String id) async {
    final a = _map()[id];
    if (a == null || a.kind != AccessoryKind.momentary) return;
    final c = _ch(id);
    c.pressHeld = false;
    if (!_box.canCommand) return; // the box's own timer ends it at maxOn
    // `write 0` also cancels the box's pulse timer.
    await _write(id, on: false);
  }

  @override
  List<String> get restorable => List.unmodifiable(_restorable);

  @override
  Future<List<String>> restore() async {
    final done = <String>[];
    for (final id in [..._restorable]) {
      final a = _map()[id];
      if (a == null || a.kind != AccessoryKind.latching) continue;
      final r = await _write(id, on: true);
      if (r.ok) done.add(a.label);
    }
    _restorable.clear();
    if (done.isNotEmpty) _toast('Restored: ${done.join(', ')}');
    _changed();
    return done;
  }

  @override
  String? get allLightsOffBlocked => _box.offlineReason;

  @override
  bool get allLightsOffNeedsHold => _motion.moving;

  @override
  bool get moving => _motion.moving;

  @override
  Future<AccessoryResult> allLightsOff() async {
    final why = allLightsOffBlocked;
    if (why != null) return AccessoryResult(AccessoryOutcome.refused, why);
    if (allLightsOffNeedsHold) {
      return const AccessoryResult(
          AccessoryOutcome.refused, 'Hold to turn the lights off');
    }
    return _allOff();
  }

  /// Every mapped light function that reads on, written off (aux, horn and
  /// garage are not lights). Nothing stays locked: each can be turned on
  /// again as usual. Then, after [illSettle], the ILL hint.
  Future<AccessoryResult> _allOff() async {
    var n = 0, failed = 0;
    for (final a in _map().accessories) {
      if (!a.id.startsWith('light.') || a.role == null) continue;
      if (!(_channels[a.id]?.on ?? false)) continue;
      final r = await _write(a.id, on: false);
      if (r.ok) {
        n++;
      } else {
        failed++;
      }
    }
    if (failed > 0) {
      return AccessoryResult(AccessoryOutcome.notConfirmed,
          "$failed light${failed == 1 ? '' : 's'} didn't switch off");
    }
    // The headlights are wired in parallel with the factory switch: with
    // that switch on, the lamps stay lit whatever the relay does.
    await Future<void>.delayed(illSettle);
    if (_illStillOn()) {
      return const AccessoryResult(AccessoryOutcome.confirmed, kDashSwitchHint);
    }
    return AccessoryResult(AccessoryOutcome.confirmed,
        n == 0 ? 'Lights already off' : 'Lights off');
  }

  /// How long the ILL input gets to follow the relays before the hint.
  static const Duration illSettle = Duration(seconds: 1);

  /// The readback of [id] (null before the first read), for cart_core's
  /// own users (the headlight fallback for `body.lights`).
  bool? readback(String id) => _channels[id]?.on;
}
