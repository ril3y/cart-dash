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
/// - **Opens** on fresh charging state or a charging/topping phase unless
///   the charger is reported unplugged (`battery.plugged` false). Started at the
///   device's own count when the head unit arrives mid-charge
///   (`battery.charge_minutes`: start = now − minutes, as charger-kit's
///   `ChargeCycle`), else when first seen.
/// - **Closes** after [closeDebounce] at the first inactive observation.
///   AC loss takes precedence. Otherwise the terminal outcome determines
///   the reason, with [EndReasons.stopped] when the outcome is unknown.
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
///   charging, a new one opens. A first status that is not charging closes
///   it at once only when the charger says unplugged. Plugged in but idle
///   (between finishing pulses?) waits [closeDebounce] for an outcome; no
///   plug state at all (the controller is up before the charger's BLE, and
///   says idle) waits [restartGrace] for the charger, then `lost`. Charging
///   meanwhile resumes it, so no false "complete" is ever posted
///   (2026-12-14: a reinstall mid-bulk logged a 1-minute "complete"
///   charge). The wait runs out even if the status goes quiet, and a
///   session left open with no fresh status at all since start-up is
///   closed as `lost` after [restartGrace].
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
    this.restartGrace = const Duration(minutes: 2),
    this.saveEvery = const Duration(seconds: 30),
    this.clockConfirmed,
  });

  final LogStore store;

  /// Whether the dash's clock is confirmed right now (null: not tracked;
  /// sessions keep [SessionRecord.clockConfirmed] null).
  final bool Function()? clockConfirmed;

  /// [s] with this write's clock evidence: confirmed only while every
  /// write so far was ([fresh]: a new session, no earlier writes).
  SessionRecord _confirm(SessionRecord s, {bool fresh = false}) {
    final now = clockConfirmed;
    if (now == null) return s;
    final before = fresh || (s.clockConfirmed ?? false);
    return s.copyWith(clockConfirmed: before && now());
  }

  final Duration closeDebounce;
  final Duration lostGrace;
  final Duration resumeGap;
  final Duration startTolerance;

  /// After a restart, how long a session left open waits for a charger's
  /// plug state before a not-charging status may close it.
  final Duration restartGrace;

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
        Keys.batteryChargePhase,
        Keys.batteryChargeOutcome,
        Keys.batteryChargeAh,
        Keys.batterySocPct,
        Keys.batteryTempC,
        ...ChargerExtras.keys,
      ];

  SessionRecord? _current;

  /// The latest `battery.charge_end_soc_pct`, read with the outcome.
  Signal? _terminal;

  /// Which store rows (sim or real) were loaded; null = none yet.
  bool? _loadedSim;

  /// The open session came from the store and still needs the same-charge
  /// check.
  bool _check = false;

  /// A session left open by the last run, waiting (since then) for the
  /// charger to say whether it is still charging.
  DateTime? _restartWaitSince;
  String? _restartWaitKind;

  /// Since when no fresh status has come at all (start-up).
  DateTime? _quietSince;

  /// A fresh "not charging" was seen since start-up, so a charge that
  /// starts now is seen from its real start.
  bool _sawIdle = false;
  DateTime? _pendingSince;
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
    final state = read(Keys.batteryState);
    final plugSig = read(Keys.batteryPlugged);
    final phase = read(Keys.batteryChargePhase);
    final phaseAge = phase == null ? null : now.difference(phase.timestamp);
    final freshPhase = phase != null &&
        phase.isFresh &&
        phaseAge != null &&
        !phaseAge.isNegative &&
        phaseAge <= Keys.spec(Keys.batteryChargePhase)!.maxAge!;
    final runningPhase =
        freshPhase && (phase.value == 'charging' || phase.value == 'topping');
    final c = state != null && state.isFresh && state.asString != null
        ? state
        : freshPhase
            ? phase
            : plugSig != null && plugSig.isFresh && plugSig.asBool == false
                ? plugSig
                : null;
    if (c == null) {
      final open = _current;
      if (open != null &&
          !_check &&
          now.difference(open.lastSeenAt) > lostGrace) {
        _close(open.lastSeenAt, EndReasons.lost, events);
      } else if (open != null && _check) {
        // A restart wait still runs out when the status goes quiet.
        final since = _restartWaitSince;
        if (since != null && now.difference(since) >= restartGrace) {
          _close(open.lastSeenAt, EndReasons.lost, events);
        }
      } else if (_loadedSim == null) {
        // No fresh status at all since start-up: a session the last run
        // left open is not left open for good. Lost, at last seen (a
        // charge that shows up again within resumeGap is reopened).
        final since = _quietSince ??= now;
        if (now.difference(since) >= restartGrace) {
          for (final sim in [false, true]) {
            final stored = store.openSession(type, sim: sim);
            if (stored == null) continue;
            final closed = stored.copyWith(
                endedAt: stored.lastSeenAt, endReason: EndReasons.lost);
            store.updateSession(closed);
            events.add(SessionClosed(closed));
          }
        }
      }
      return events;
    }
    final sim = c.quality == SignalQuality.sim;
    if (_loadedSim != sim) _load(sim, events);

    double? freshNum(String k) {
      final s = read(k);
      return s != null && s.isFresh ? s.asDouble : null;
    }

    final ac = plugSig != null &&
            plugSig.isFresh &&
            (plugSig.quality == SignalQuality.sim) == sim
        ? plugSig.asBool
        : null;
    final charging = state == c && c.value == 'charging';
    final samePhase = freshPhase && (phase.quality == SignalQuality.sim) == sim;
    final observed = read(Keys.batteryChargeOutcome);
    _terminal = read(Keys.batteryChargeEndSocPct);
    final openStart = _current?.startedAt;
    final outcome = observed != null &&
            observed.isFresh &&
            (observed.quality == SignalQuality.sim) == sim &&
            openStart != null &&
            !observed.timestamp.isBefore(openStart) &&
            !observed.timestamp.isAfter(now) &&
            const {'complete', 'interrupted', 'fault', 'unknown'}
                .contains(observed.value)
        ? observed
        : null;
    // Post-charge maintenance can follow a terminal event. Without an
    // outcome it holds an existing episode through a quiet current sample.
    final maintaining = samePhase && phase.value == 'maintaining';
    final active = (ac ?? true) &&
        (charging ||
            (samePhase && runningPhase) ||
            (maintaining && _current != null && outcome == null));
    final minutes = sim ? null : freshNum(Keys.batteryChargeMinutes);
    final implied = active && minutes != null && minutes >= 0
        ? now.subtract(Duration(seconds: (minutes * 60).round()))
        : null;
    final endReason = ac == false
        ? EndReasons.unplugged
        : switch (outcome?.value) {
            'complete' => EndReasons.complete,
            'interrupted' => EndReasons.interrupted,
            'fault' => EndReasons.fault,
            _ => EndReasons.stopped,
          };

    // A session left open by the last run: same charge, or over?
    var open = _current;
    if (open != null && _check && !active && (ac ?? true)) {
      // Not yet evidence the charge is over. No plug state at all (the
      // controller is up before the charger's BLE, saying idle): wait
      // restartGrace for the charger, then lost. A charger saying plugged
      // in but not charging may be between finishing pulses: the usual
      // closeDebounce, then use the available terminal evidence. Either way it ends where it was last
      // seen, and charging in the meantime resumes it.
      final missing = ac == null && outcome == null;
      final kind = missing ? 'no charger' : 'idle';
      if (_restartWaitKind != kind || now.isBefore(_restartWaitSince!)) {
        _restartWaitKind = kind;
        _restartWaitSince = now;
      }
      final wait = missing ? restartGrace : closeDebounce;
      if (now.difference(_restartWaitSince!) >= wait) {
        _close(open.lastSeenAt, missing ? EndReasons.lost : endReason, events,
            outcomeAt: outcome?.timestamp);
      }
      return events;
    }
    if (open != null && _check) {
      _check = false;
      _restartWaitSince = null;
      _restartWaitKind = null;
      if (!active) {
        // The charger says unplugged: over at once.
        _close(open.lastSeenAt, endReason, events);
        open = null;
      } else if (!now.isBefore(open.lastSeenAt) &&
          now.difference(open.lastSeenAt) <= resumeGap &&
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
          !now.isBefore(last.lastSeenAt) &&
          now.difference(last.lastSeenAt) <= resumeGap &&
          _sameStart(last, implied)) {
        _current = _confirm(last.copyWith(reopen: true, lastSeenAt: now));
        store.updateSession(_current!);
        _savedAt = now;
        events.add(SessionResumed(_current!));
        return events;
      }
      final fromCount = implied != null && implied.isBefore(now);
      final young = minutes != null && minutes <= 2;
      _current = store.insertSession(_confirm(
          SessionRecord(
            type: type,
            sim: sim,
            source: c.source,
            startedAt: fromCount ? implied : now,
            startKnown: implied != null || _sawIdle,
            lastSeenAt: now,
            startSoc: _sawIdle || young ? freshNum(Keys.batterySocPct) : null,
          ),
          fresh: true));
      _savedAt = now;
      _pendingSince = null;
      events.add(SessionOpened(_current!));
      return events;
    }

    if (!active) {
      if (_pendingSince == null || now.isBefore(_pendingSince!)) {
        _pendingSince = now;
      }
      if (now.difference(_pendingSince!) >= closeDebounce) {
        // Ended at the earlier of: when its device says it did (the
        // outcome's time), and when it was first seen not charging.
        final outcomeAt = ac == false ? null : outcome?.timestamp;
        final pending = _pendingSince!;
        _close(
            outcomeAt != null && outcomeAt.isBefore(pending)
                ? outcomeAt
                : pending,
            endReason,
            events,
            outcomeAt: outcomeAt);
      }
      return events;
    }
    _pendingSince = null;

    if (implied != null &&
        open.startKnown &&
        implied.difference(open.startedAt) > startTolerance) {
      // The device's count restarted: a new charge began while we were
      // away. End the old one where it was last seen; open the new one.
      _close(open.lastSeenAt, EndReasons.replaced, events);
      return [...events, ...update(read, now)];
    }
    var next = _confirm(open.copyWith(lastSeenAt: now));
    // Losing clock confirmation is saved at once.
    var changed = next.clockConfirmed != open.clockConfirmed;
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

  void _close(DateTime end, String reason, List<SessionEvent> events,
      {DateTime? outcomeAt}) {
    final open = _current!;
    final at = end.isBefore(open.startedAt) ? open.startedAt : end;
    var closed = _confirm(open.copyWith(endedAt: at, endReason: reason));
    if (outcomeAt == null) {
      store.updateSession(closed);
    } else {
      // The dash's SOC as this outcome left it: from the same origin (live
      // or sim) and published with exactly the outcome's time (in memory:
      // to the microsecond).
      final t = _terminal;
      closed = store.closeWithOutcome(closed, outcomeAt,
          endSoc: t != null &&
                  t.isFresh &&
                  (t.quality == SignalQuality.sim) == closed.sim &&
                  t.timestamp.isAtSameMomentAs(outcomeAt)
              ? t.asDouble
              : null);
    }
    _current = null;
    _pendingSince = null;
    _check = false;
    _restartWaitSince = null;
    _restartWaitKind = null;
    events.add(SessionClosed(closed));
  }
}
