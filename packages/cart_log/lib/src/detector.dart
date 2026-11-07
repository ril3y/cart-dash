import 'package:vehicle_bus/vehicle_bus.dart';

import 'extras.dart';
import 'model.dart';
import 'store.dart';

/// Reads the latest value of a bus key (`VehicleBus.latest`).
typedef BusRead = Signal? Function(String key);

sealed class SessionEvent {
  const SessionEvent(this.session);
  final SessionRecord session;
}

/// A new session began (already stored, with its id).
class SessionOpened extends SessionEvent {
  const SessionOpened(super.session);
}

/// A session left open (app restart) or closed as lost came back.
class SessionResumed extends SessionEvent {
  const SessionResumed(super.session);
}

/// Start time or last-seen changed (backdated, or a heartbeat saved).
class SessionUpdated extends SessionEvent {
  const SessionUpdated(super.session);
}

class SessionClosed extends SessionEvent {
  const SessionClosed(super.session);
}

/// A session ended without being worth keeping (a trip shorter than
/// `kTripKeepMeters`); already removed from the store, no summary.
class SessionDiscarded extends SessionEvent {
  const SessionDiscarded(super.session);
}

/// Finds sessions of one type from the bus and keeps their rows in the
/// store. Pure logic: time comes in with every [update].
abstract interface class SessionDetector {
  String get type;

  /// What the recorder samples while a session of this type is open.
  List<String> get signals;

  SessionRecord? get current;

  /// At start-up: closes stored sessions left open too long ago to resume.
  List<SessionEvent> start(DateTime now);

  List<SessionEvent> update(BusRead read, DateTime now);

  /// Writes the open session's last-seen time (before the app goes away).
  void persist();
}

/// Detects charges from the pack model (`battery.*`), whatever sees the
/// charge: a charger, a BMS, a shunt, or a controller that measures the
/// current going in.
///
/// - **Opens** when `battery.state` is (fresh) `charging` and a charger is
///   not reported unplugged (`battery.plugged` false). Started at the
///   device's own count when the head unit arrives mid-charge
///   (`battery.charge_minutes`: start = now − minutes, as charger-kit's
///   `ChargeCycle`), else when first seen.
/// - **Closes** once it is not charging any more: complete, or unplugged
///   when `battery.plugged` says so, after [closeDebounce] so one odd
///   reading doesn't end a charge; the end is when it was first seen not
///   charging.
/// - **Link lost** (no fresh state, e.g. a BLE blip, or the charger losing
///   power when unplugged): the session stays open for [lostGrace],
///   then closes at the last time it was seen (`lost`). If the same charge
///   shows up again within [resumeGap] it is reopened, not duplicated. So
///   is a charge closed any other way whose device count ties the new
///   one to it (the Lester finishes in current pulses; a head unit that
///   restarts between two sees the charge end, then go on).
/// - **App restart:** a session left open in the store is resumed on the
///   first fresh status when it is still charging, it was last seen
///   within [resumeGap] and the device's implied start agrees within
///   [startTolerance]; otherwise it is closed where it was last seen and, if
///   charging, a new one opens.
/// - A charge whose implied start jumps later than the open one's (a new
///   charge began while the head unit was away) replaces it. One whose
///   count says it began earlier than the open one by more than
///   [startTolerance] dates the open one back: a start the detector took
///   from a seen idle (the controller up before the charger after a
///   restart) was the dash's, not the charge's.
///
/// Simulated data is kept apart (`sim` sessions), and a simulated
/// minutes-charging count is ignored: the charging script compresses an
/// 8 h charge into minutes, so it would date the start hours back.
class ChargeDetector implements SessionDetector {
  ChargeDetector(
    this.store, {
    this.closeDebounce = const Duration(seconds: 15),
    this.lostGrace = const Duration(minutes: 5),
    this.resumeGap = const Duration(minutes: 30),
    this.startTolerance = const Duration(minutes: 5),
    this.saveEvery = const Duration(seconds: 30),
  });

  final LogStore store;
  final Duration closeDebounce;
  final Duration lostGrace;
  final Duration resumeGap;
  final Duration startTolerance;

  /// How often the open session's last-seen time is written.
  final Duration saveEvery;

  @override
  String get type => SessionTypes.charge;

  @override
  List<String> get signals => const [
        Keys.batteryVoltage,
        Keys.batteryCurrent,
        Keys.batteryState,
        Keys.batteryPlugged,
        Keys.batteryStage,
        Keys.batteryChargeAh,
        Keys.batterySocPct,
        Keys.batteryTempC,
        ...ChargerExtras.keys,
      ];

  SessionRecord? _current;

  /// Which store rows (sim or real) were loaded; null = none yet.
  bool? _loadedSim;

  /// The open session came from the store and still needs the same-charge
  /// check.
  bool _check = false;

  /// A fresh "not charging" was seen since start-up, so a charge that
  /// starts now is seen from its real start.
  bool _sawIdle = false;
  DateTime? _pendingSince;
  String? _pendingReason;
  DateTime? _savedAt;

  @override
  SessionRecord? get current => _current;

  @override
  List<SessionEvent> start(DateTime now) {
    final events = <SessionEvent>[];
    for (final sim in [false, true]) {
      final open = store.openSession(type, sim: sim);
      if (open == null || open.id == _current?.id) continue;
      if (now.difference(open.lastSeenAt) > resumeGap) {
        final closed =
            open.copyWith(endedAt: open.lastSeenAt, endReason: EndReasons.lost);
        store.updateSession(closed);
        events.add(SessionClosed(closed));
      }
    }
    return events;
  }

  @override
  void persist() {
    final c = _current;
    if (c != null) store.updateSession(c);
  }

  @override
  List<SessionEvent> update(BusRead read, DateTime now) {
    final events = <SessionEvent>[];
    final c = read(Keys.batteryState);
    final fresh = c != null && c.isFresh && c.asString != null;
    if (!fresh) {
      final open = _current;
      if (open != null &&
          !_check &&
          now.difference(open.lastSeenAt) > lostGrace) {
        _close(open.lastSeenAt, EndReasons.lost, events);
      }
      return events;
    }
    final sim = c.quality == SignalQuality.sim;
    if (_loadedSim != sim) _load(sim, events);

    double? freshNum(String k) {
      final s = read(k);
      return s != null && s.isFresh ? s.asDouble : null;
    }

    final plugSig = read(Keys.batteryPlugged);
    final ac = plugSig != null && plugSig.isFresh ? plugSig.asBool : null;
    final charging = c.value == 'charging';
    final active = charging && (ac ?? true);
    final minutes = sim ? null : freshNum(Keys.batteryChargeMinutes);
    final implied = active && minutes != null && minutes >= 0
        ? now.subtract(Duration(seconds: (minutes * 60).round()))
        : null;
    final endReason = ac == false ? EndReasons.unplugged : EndReasons.complete;

    // A session left open by the last run: same charge, or over?
    var open = _current;
    if (open != null && _check) {
      _check = false;
      if (!active) {
        _close(open.lastSeenAt, endReason, events);
        open = null;
      } else if (now.difference(open.lastSeenAt) <= resumeGap &&
          _sameStart(open, implied)) {
        events.add(SessionResumed(open));
      } else {
        _close(open.lastSeenAt, EndReasons.lost, events);
        open = null;
      }
    }

    if (open == null) {
      if (!active) {
        _sawIdle = true;
        return events;
      }
      // The same charge again: one that was lost, or any recent one the
      // charger's count ties this to (a charge finishing in pulses across
      // a restart). Without a count only a lost one is the same.
      final last = store.latestSession(type, sim: sim);
      if (last != null &&
          !last.isOpen &&
          (last.endReason == EndReasons.lost || implied != null) &&
          now.difference(last.lastSeenAt) <= resumeGap &&
          _sameStart(last, implied)) {
        _current = last.copyWith(reopen: true, lastSeenAt: now);
        store.updateSession(_current!);
        _savedAt = now;
        events.add(SessionResumed(_current!));
        return events;
      }
      final fromCount = implied != null && implied.isBefore(now);
      final young = minutes != null && minutes <= 2;
      _current = store.insertSession(SessionRecord(
        type: type,
        sim: sim,
        source: c.source,
        startedAt: fromCount ? implied : now,
        startKnown: implied != null || _sawIdle,
        lastSeenAt: now,
        startSoc: _sawIdle || young ? freshNum(Keys.batterySocPct) : null,
      ));
      _savedAt = now;
      _pendingSince = null;
      events.add(SessionOpened(_current!));
      return events;
    }

    if (!active) {
      _pendingSince ??= now;
      _pendingReason = endReason;
      if (now.difference(_pendingSince!) >= closeDebounce) {
        _close(_pendingSince!, _pendingReason!, events);
      }
      return events;
    }
    _pendingSince = null;
    _pendingReason = null;

    if (implied != null &&
        open.startKnown &&
        implied.difference(open.startedAt) > startTolerance) {
      // The device's count restarted: a new charge began while we were
      // away. End the old one where it was last seen; open the new one.
      _close(open.lastSeenAt, EndReasons.replaced, events);
      return [...events, ...update(read, now)];
    }
    var next = open.copyWith(lastSeenAt: now);
    var changed = false;
    // The charger's count dates the start: back from first seen, or, when
    // the start was taken from a seen idle (the controller up before the
    // charger after a restart), back past the tolerance.
    if (implied != null &&
        open.startedAt.difference(implied) >
            (open.startKnown ? startTolerance : Duration.zero)) {
      next = next.copyWith(startedAt: implied, startKnown: true);
      changed = true;
    }
    _current = next;
    final saved = _savedAt;
    if (changed || saved == null || now.difference(saved) >= saveEvery) {
      store.updateSession(next);
      _savedAt = now;
      events.add(SessionUpdated(next));
    }
    return events;
  }

  /// Whether a charge whose charger-implied start is [implied] is the one
  /// recorded as [s]. Unknown (no count) counts as the same: the time gap
  /// decides.
  bool _sameStart(SessionRecord s, DateTime? implied) {
    if (implied == null) return true;
    if (s.startKnown) {
      return implied.difference(s.startedAt).abs() <= startTolerance;
    }
    return !implied.isAfter(s.startedAt.add(startTolerance));
  }

  /// First fresh data of a kind (sim or real): pick up a session the last
  /// run left open; drop one of the other kind.
  void _load(bool sim, List<SessionEvent> events) {
    final other = _current;
    if (other != null) _close(other.lastSeenAt, EndReasons.lost, events);
    _loadedSim = sim;
    _sawIdle = false;
    _current = store.openSession(type, sim: sim);
    _check = _current != null;
  }

  void _close(DateTime end, String reason, List<SessionEvent> events) {
    final open = _current!;
    final at = end.isBefore(open.startedAt) ? open.startedAt : end;
    final closed = open.copyWith(endedAt: at, endReason: reason);
    store.updateSession(closed);
    _current = null;
    _pendingSince = null;
    _pendingReason = null;
    _check = false;
    events.add(SessionClosed(closed));
  }
}
