import 'dart:async';

import 'package:vehicle_bus/vehicle_bus.dart';

import 'source_mode.dart';

/// The only charger commands the dash may ever send (spec 1, 4.1).
enum ChargerCommand { start, stop, equalize }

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

/// One accepted command.
class CommandLogEntry {
  const CommandLogEntry(this.at, this.command, this.mode, this.note);
  final DateTime at;
  final ChargerCommand command;
  final SourceMode mode;
  final String note;
  @override
  String toString() => '${at.toIso8601String()} ${command.name} '
      '[${mode.name}] $note';
}

/// Executes confirmed charger commands.
///
/// M0: in sim mode a command is checked and **logged only**; nothing is sent
/// to the simulator or to any charger. Every other mode throws
/// [UnsupportedError] until the charger is wired for real (M2+).
///
/// Refused when: the intent is foreign, spent or expired; the cart is
/// moving (`|drive.speed_mph| > 0`, either direction, last known value, even
/// if stale); or the charger link has been released to the phone.
class ChargerCommandGate {
  ChargerCommandGate(
      {required this.mode,
      required VehicleBus bus,
      required bool Function() chargerReleased,
      DateTime Function()? clock})
      : _bus = bus,
        _released = chargerReleased,
        _now = clock ?? DateTime.now {
    issuer = IntentIssuer._(_now);
  }

  final SourceMode mode;
  final VehicleBus _bus;
  final bool Function() _released;
  final DateTime Function() _now;
  late final IntentIssuer issuer;
  final List<CommandLogEntry> _log = [];
  final _entries = StreamController<CommandLogEntry>.broadcast();

  List<CommandLogEntry> get log => List.unmodifiable(_log);
  Stream<CommandLogEntry> get entries => _entries.stream;

  /// Why [command] is unavailable right now (for greying out the button),
  /// or null when it may be confirmed.
  String? blockedReason(ChargerCommand command) {
    final speed = _bus.latest(Keys.speedMph)?.asDouble;
    // Reverse is negative: any non-zero magnitude counts as moving.
    if (speed != null && speed.abs() > 0) return 'cart is moving';
    if (_released()) return 'charger released to the phone';
    if (mode != SourceMode.sim) {
      return 'charger commands are not enabled in this build';
    }
    return null;
  }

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
    if (mode != SourceMode.sim) {
      throw UnsupportedError(
          'charger commands are only logged in sim mode in M0');
    }
    if (blocked != null) throw IntentRejected(blocked);
    final e = CommandLogEntry(
        now, intent.command, mode, 'M0 sim: logged only, nothing sent');
    _log.add(e);
    _entries.add(e);
    return e;
  }

  Future<void> dispose() => _entries.close();
}
