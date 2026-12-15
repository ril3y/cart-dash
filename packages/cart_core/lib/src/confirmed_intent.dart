import 'dart:async';

import 'package:vehicle_bus/vehicle_bus.dart';

import 'charger_command_link.dart';
import 'source_mode.dart';

/// The only charger commands the dash may ever send (spec 1, 4.1).
///
/// No Equalize: the charger decides when to equalize from its battery
/// profile (owner, 2026-10-26). The equalize *stage* is still shown.
enum ChargerCommand { start, stop }

/// Proof that the driver held the confirm control on the built-in Charging
/// screen. Only an [IntentIssuer] can mint one, from a [HoldToken] it timed
/// itself; it is single-use, expires after [IntentIssuer.ttl], and is bound
/// to one command and one issuer.
final class ConfirmedIntent {
  ConfirmedIntent._(this.command, this.issuedAt, this._issuer, this.serial);

  final ChargerCommand command;
  final DateTime issuedAt;
  final IntentIssuer _issuer;
  final int serial;
  bool _spent = false;

  bool get spent => _spent;

  @override
  String toString() => 'ConfirmedIntent(#$serial ${command.name})';
}

/// A hold in progress on the confirm control. Only
/// [IntentIssuer.beginHold] makes one; the issuer stamps the start with its
/// own clock, so the caller never reports how long it was held.
final class HoldToken {
  HoldToken._(this.command, this._startedAt, this._issuer);

  final ChargerCommand command;
  final DateTime _startedAt;
  final IntentIssuer _issuer;
  bool _released = false;

  bool get released => _released;

  @override
  String toString() => 'HoldToken(${command.name})';
}

class IntentRejected implements Exception {
  const IntentRejected(this.reason);
  final String reason;
  @override
  String toString() => 'IntentRejected: $reason';
}

/// Mints [ConfirmedIntent]s. `CartCore` hands this to the built-in
/// Charging screen's hold-to-confirm dialog only; mini apps have no path
/// to it (no scope or event exists for charger commands).
final class IntentIssuer {
  IntentIssuer._(this._now);

  /// How long the confirm control must be held.
  static const Duration minHold = Duration(milliseconds: 1500);

  /// A hold longer than this is treated as abandoned (start again).
  static const Duration maxHold = Duration(seconds: 30);

  /// How long a minted intent stays valid.
  static const Duration ttl = Duration(seconds: 10);

  final DateTime Function() _now;
  int _serial = 0;

  /// Called by the hold-to-confirm control when the finger goes down.
  HoldToken beginHold(ChargerCommand command) =>
      HoldToken._(command, _now(), this);

  /// Called when the finger lifts. The hold time is measured here, with the
  /// issuer's clock, from [beginHold]; anything under [minHold] (or over
  /// [maxHold]) is rejected. A token can be released once.
  ConfirmedIntent release(HoldToken token) {
    if (!identical(token._issuer, this)) {
      throw const IntentRejected('hold was not started by this issuer');
    }
    if (token._released) throw const IntentRejected('hold already released');
    token._released = true;
    final now = _now();
    final held = now.difference(token._startedAt);
    if (held < minHold) {
      throw IntentRejected('held ${held.inMilliseconds} ms; '
          'hold at least ${minHold.inMilliseconds} ms to confirm');
    }
    if (held > maxHold) {
      throw const IntentRejected('hold too long; press and hold again');
    }
    return ConfirmedIntent._(token.command, now, this, ++_serial);
  }
}

/// What happened to a command, as recorded in [ChargerCommandGate.log].
enum CommandOutcome {
  /// Sim mode: checked and logged, nothing sent.
  logged,

  /// Live: handed to the charger and acknowledged by it.
  sent,

  /// Live: the expected change showed up on the bus.
  confirmed,

  /// Live: sent, but the expected change did not show up in time.
  notConfirmed,

  /// Live: the send itself failed (link down, refused, no answer).
  failed,
}

/// One step of a command: logged (sim), or sent / confirmed / not
/// confirmed / failed (live), with when it happened.
class CommandLogEntry {
  const CommandLogEntry(this.at, this.command, this.mode, this.note,
      [this.outcome = CommandOutcome.logged]);
  final DateTime at;
  final ChargerCommand command;
  final SourceMode mode;
  final String note;
  final CommandOutcome outcome;
  @override
  String toString() => '${at.toIso8601String()} ${command.name} '
      '[${mode.name}] ${outcome.name}: $note';
}

/// A live command that was sent but did not take effect (or could not be
/// sent). The log has the details; [reason] is short, for the UI.
class ChargerCommandFailed implements Exception {
  const ChargerCommandFailed(this.reason);
  final String reason;
  @override
  String toString() => reason;
}

/// Executes confirmed charger commands.
///
/// - Sim mode: a command is checked and **logged only**; nothing is sent to
///   the simulator or to any charger.
/// - Live mode: the command goes to the charger through the live session's
///   `ChargerClient` (Start → `startCharge`, Stop → `stopCharge`; the
///   library's write allowlist still applies), then the gate watches the
///   bus for the effect (`charger.charging` turning true / false) for up to
///   [verifyTimeout] and logs `sent`, then `confirmed` or `notConfirmed`.
/// - Bridge / replay: never (no charger to talk to).
///
/// Refused when: the intent is foreign, spent or expired; the cart is
/// moving (`|drive.speed_mph| > 0`, either direction, last known value, even
/// if stale); the charger link has been released to the phone; and, live
/// only: the owner has not accepted the charger command notice, the link is
/// not ready, another command is still being checked, or the charger's
/// state does not allow it (Charger Link's rules, see [blockedReason]).
class ChargerCommandGate {
  ChargerCommandGate(
      {required this.mode,
      required VehicleBus bus,
      required bool Function() chargerReleased,
      this.unavailableReason,
      bool Function()? noticeAccepted,
      ChargerCommandLink? link,
      this.verifyTimeout = const Duration(seconds: 30),
      DateTime Function()? clock})
      : _bus = bus,
        _released = chargerReleased,
        _noticeAccepted = noticeAccepted ?? _never,
        _link = link,
        _now = clock ?? DateTime.now {
    issuer = IntentIssuer._(_now);
  }

  static bool _never() => false;

  /// [blockedReason] until the owner accepts the charger command notice
  /// (the app opens the notice when the greyed button is tapped).
  static const noticeReason = 'accept the charger command notice first';

  /// Charger Link's start rule: below this the charger sees no battery.
  static const minBatteryVolts = 12.0;

  /// A charger that cannot run never accepts an intent (including in sim).
  final String? unavailableReason;
  final SourceMode mode;
  final VehicleBus _bus;
  final bool Function() _released;
  final bool Function() _noticeAccepted;
  final ChargerCommandLink? _link;
  final DateTime Function() _now;

  /// How long a live command has to show its effect on the bus.
  final Duration verifyTimeout;
  late final IntentIssuer issuer;
  final List<CommandLogEntry> _log = [];
  final _entries = StreamController<CommandLogEntry>.broadcast();
  ChargerCommand? _pending;

  List<CommandLogEntry> get log => List.unmodifiable(_log);
  Stream<CommandLogEntry> get entries => _entries.stream;

  /// Why [command] is unavailable right now (for greying out the button),
  /// or null when it may be confirmed.
  ///
  /// Live rules, ported from Charger Link (`ui/charge_actions.dart`):
  /// Start only when not charging, with AC present, no charger fault (other
  /// than `short`, which Charger Link ignores too) and a battery connected
  /// (>= [minBatteryVolts]); Stop only while charging. Charger values must
  /// be fresh (a stale value means the link is not giving us the state).
  String? blockedReason(ChargerCommand command) {
    if (unavailableReason != null) return unavailableReason;
    final speed = _bus.latest(Keys.speedMph)?.asDouble;
    // Reverse is negative: any non-zero magnitude counts as moving.
    if (speed != null && speed.abs() > 0) return 'cart is moving';
    if (_released()) return 'charger released to the phone';
    if (mode == SourceMode.sim) return null;
    if (mode != SourceMode.live) {
      return 'charger commands need the live charger';
    }
    if (!_noticeAccepted()) return noticeReason;
    if (_pending != null) return 'checking the last command…';
    final link = _link;
    if (link == null || !link.ready) return 'charger link not ready';
    final charging = _fresh(Keys.chargerCharging);
    if (charging is! bool) return 'waiting for the charger…';
    switch (command) {
      case ChargerCommand.stop:
        return charging ? null : 'not charging';
      case ChargerCommand.start:
        if (charging) return 'already charging';
        if (_fresh(Keys.chargerAcPresent) != true) {
          return 'the charger has no AC power';
        }
        final fault = _fresh(Keys.chargerLedFault);
        if (fault is String && fault != 'short') {
          return 'the charger reports a fault: ${_words(fault)}';
        }
        final volts = _fresh(Keys.chargerVolts);
        if (volts is! num) return 'waiting for the charger…';
        if (volts < minBatteryVolts) return 'no battery detected';
        return null;
    }
  }

  /// The bus value of [key] when fresh, else null.
  Object? _fresh(String key) {
    final s = _bus.latest(key);
    return s == null || s.isStale ? null : s.value;
  }

  static String _words(String camel) => camel
      .replaceAllMapped(RegExp('[A-Z]'), (m) => ' ${m[0]!.toLowerCase()}')
      .trim();

  Future<CommandLogEntry> execute(ConfirmedIntent intent) async {
    if (!identical(intent._issuer, issuer)) {
      throw const IntentRejected('intent was not issued by this gate');
    }
    if (intent._spent) throw const IntentRejected('intent already used');
    intent._spent = true;
    final now = _now();
    if (now.difference(intent.issuedAt) > IntentIssuer.ttl) {
      throw const IntentRejected('intent expired; confirm again');
    }
    final blocked = blockedReason(intent.command);
    if (blocked != null) throw IntentRejected(blocked);
    if (mode == SourceMode.sim) {
      return _add(CommandLogEntry(
          now, intent.command, mode, 'sim: logged only, nothing sent'));
    }
    return _sendAndVerify(intent.command, _link!);
  }

  Future<CommandLogEntry> _sendAndVerify(
      ChargerCommand c, ChargerCommandLink link) async {
    _pending = c;
    // Watch before sending, so a fast poll cannot slip past.
    final want = c == ChargerCommand.start;
    final sub = _bus.subscribe([Keys.chargerCharging], replayLatest: false);
    final seen = Completer<void>();
    sub.signals.listen((s) {
      if (!s.isStale && s.value == want && !seen.isCompleted) seen.complete();
    });
    try {
      try {
        await link.send(c);
      } on Object catch (e) {
        final why = 'not sent: ${_describe(e)}';
        _add(CommandLogEntry(_now(), c, mode, why, CommandOutcome.failed));
        throw ChargerCommandFailed(why);
      }
      final sentAt = _now();
      _add(CommandLogEntry(
          sentAt, c, mode, 'sent to the charger', CommandOutcome.sent));
      // Ask now rather than waiting for the next scheduled poll.
      unawaited(link.poll().then((_) {}, onError: (Object _) {}));
      final effect = want ? 'charging started' : 'charging stopped';
      try {
        await seen.future.timeout(verifyTimeout);
      } on TimeoutException {
        final why = 'not confirmed: no "$effect" from the charger within '
            '${verifyTimeout.inSeconds} s';
        _add(
            CommandLogEntry(_now(), c, mode, why, CommandOutcome.notConfirmed));
        throw ChargerCommandFailed(why);
      }
      final took = _now().difference(sentAt).inSeconds;
      return _add(CommandLogEntry(_now(), c, mode,
          'confirmed: $effect (after $took s)', CommandOutcome.confirmed));
    } finally {
      _pending = null;
      await sub.cancel();
    }
  }

  static String _describe(Object e) => switch (e) {
        TimeoutException() => 'the charger did not answer',
        StateError(:final message) => message,
        ArgumentError(:final message) => '$message',
        _ => '$e',
      };

  CommandLogEntry _add(CommandLogEntry e) {
    _log.add(e);
    if (!_entries.isClosed) _entries.add(e);
    return e;
  }

  Future<void> dispose() => _entries.close();
}
