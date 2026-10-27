import 'dart:typed_data';

import 'accessory_map.dart';

/// Which port a console line is for (docs/specs/relay-box-and-mesh-
/// integration.md §5): each has its own allowlist.
enum GuardPort { session, accessory, messages, admin }

/// One console line the guard admitted. Only [ConsoleGuard] makes one, and
/// `MeshNodeSession.run` takes nothing else, so every byte cart_core sends
/// to the box passed the allowlist (no_command_surface_test checks it).
final class GuardedLine {
  const GuardedLine._(this.line, this.port);

  /// The command, without its terminator (the runner adds the one `\r`).
  final String line;
  final GuardPort port;

  @override
  String toString() => 'GuardedLine(${port.name}: $line)';
}

/// The guard refused to build a line; nothing was sent.
class ConsoleRefused implements Exception {
  const ConsoleRefused(this.reason);
  final String reason;
  @override
  String toString() => 'ConsoleRefused: $reason';
}

/// Message text as it will go out, and what the sanitizer took away.
class SanitizedText {
  const SanitizedText(this.text,
      {this.droppedNonAscii = false, this.truncated = false});

  /// Printable ASCII (0x20-0x7E), at most [kMaxMessageBytes] bytes.
  final String text;

  /// Characters outside printable ASCII were removed (receivers would show
  /// them as dots; CR/LF would start a second console command).
  final bool droppedNonAscii;

  /// Cut to [kMaxMessageBytes].
  final bool truncated;
}

/// BM2's limit for one message, DM or broadcast (`DM_MAX_USER_PAYLOAD`).
const int kMaxMessageBytes = 120;

/// BM2's petname limit (`FAVORITE_NAME_CAP` 20, with the NUL).
const int kMaxPetnameLength = 19;

/// Folds common smart punctuation to ASCII, then keeps printable ASCII
/// (0x20-0x7E) only and caps the result at [kMaxMessageBytes] bytes
/// (spec §5, "Outbound text sanitizer"). CR, LF, BS, DEL and every other
/// control byte go, so text can never end a console line early or edit it.
SanitizedText sanitizeMessage(String input) {
  final out = StringBuffer();
  var dropped = false;
  for (final rune in input.runes) {
    final r = _fold[rune] ?? String.fromCharCode(rune);
    for (final c in r.codeUnits) {
      if (c >= 0x20 && c <= 0x7E) {
        out.writeCharCode(c);
      } else {
        dropped = true;
      }
    }
  }
  var text = out.toString();
  final truncated = text.length > kMaxMessageBytes;
  if (truncated) text = text.substring(0, kMaxMessageBytes);
  return SanitizedText(text, droppedNonAscii: dropped, truncated: truncated);
}

const _fold = {
  0x2018: "'", 0x2019: "'", 0x201C: '"', 0x201D: '"', //
  0x2013: '-', 0x2014: '-', 0x2026: '...', 0x00A0: ' ',
};

/// The head unit's console allowlist: the equivalent of the charger's
/// packet allowlist for the relay box (spec §5). USB carries full
/// `LOCAL_SERIAL` trust, so every line is built here from typed arguments
/// and checked against its port's patterns before it can reach the box.
///
/// Never sent, by construction (no builder makes them and [admit] refuses
/// them): `reboot`, `ota`, `settings`, `json save`, `netkey`, `inject`,
/// `radiomute`, `txtap`, `wifi`, `toggle`, `ble mode` (it reboots the box,
/// bench 2026-10-27), `ble pin`, `ble bonds`.
class ConsoleGuard {
  ConsoleGuard(this._map);

  /// The accessory map in force (re-read on every line).
  final AccessoryMap Function() _map;

  /// Longest console line the box reads (`ConsoleLineReader.h`), less the
  /// terminator.
  static const int maxLine = 575;

  /// BS bytes in the line-kill preamble: more than the longest guarded
  /// line, `dm send <16hex> <120 bytes>` (144 bytes).
  static const int lineKillLength = 160;

  /// The line-kill: [lineKillLength] x BS, sent once after every open,
  /// before the first `\r` (spec §5). It empties a command a detach left
  /// half-typed in the box's line buffer, so the probe cannot run it. The
  /// one exception to the printable-only rule; only the session sends it.
  static Uint8List lineKill() =>
      Uint8List.fromList(List.filled(lineKillLength, 0x08));

  static final _hex16 = RegExp(r'^[0-9A-F]{16}$');
  static final _hex64 = RegExp(r'^[0-9A-F]{64}$');
  static final _role = RegExp(r'^RELAY_[1-6]$');

  static const _never = [
    'reboot',
    'ota',
    'settings',
    'json save',
    'netkey',
    'inject',
    'radiomute',
    'txtap',
    'wifi',
    'control gpio toggle',
    'ble mode',
    'ble pin',
    'ble bonds',
    'control auth clear',
  ];

  static final Map<GuardPort, List<RegExp>> _allow = {
    GuardPort.session: [
      RegExp(r'^(json on|log info|identity|status|peers|ble)$'),
      RegExp(r'^control gpio list$'),
      RegExp(r'^control gpio read RELAY_[1-6]$'),
      RegExp(r'^control auth list$'),
    ],
    GuardPort.accessory: [
      RegExp(r'^control gpio write RELAY_[1-6] [01]$'),
      RegExp(r'^control gpio pulse RELAY_[1-6] 1 \d{2,5}$'),
      RegExp(r'^control send [0-9A-F]{16} (write|pulse) [A-Z0-9_]+ [01]'
          r'( \d{2,5})?$'),
    ],
    GuardPort.messages: [
      RegExp(r'^send [\x20-\x7E]{1,120}$'),
      RegExp(r'^dm send [0-9A-F]{16} [\x20-\x7E]{1,120}$'),
      RegExp(r'^inbox (since|read) \d{1,10}$'),
      RegExp(r'^dm status$'),
      RegExp(r'^dm receipts( read (on|off))?$'),
      RegExp(r'^fav$'),
      RegExp(r'^fav add [0-9A-F]{16} [\x21-\x7E][\x20-\x7E]{0,18}$'),
      RegExp(r'^fav del [0-9A-F]{16}$'),
    ],
    GuardPort.admin: [
      RegExp(r'^control auth list$'),
      RegExp(r'^control auth add [0-9A-F]{64} \d{1,3}$'),
      RegExp(r'^control auth (rm|disable|enable) [0-9A-F]{16}$'),
      RegExp(r'^control gpio pulse RELAY_[1-6] 1 300$'),
    ],
  };

  /// The last line of defence: [line] is admitted for [port] only if it is
  /// printable ASCII, fits the box's line buffer, matches one of the
  /// port's patterns and starts with nothing on the never-list.
  GuardedLine admit(GuardPort port, String line) {
    for (final c in line.codeUnits) {
      if (c < 0x20 || c > 0x7E) {
        throw const ConsoleRefused('non-printable byte in a console line');
      }
    }
    if (line.length > maxLine) throw const ConsoleRefused('line too long');
    for (final n in _never) {
      if (line == n || line.startsWith('$n ')) {
        throw ConsoleRefused('"$n" is never sent from the head unit');
      }
    }
    if (!_allow[port]!.any((p) => p.hasMatch(line))) {
      throw ConsoleRefused('"$line" is not allowed on the ${port.name} port');
    }
    return GuardedLine._(line, port);
  }

  // ---- session -----------------------------------------------------------

  GuardedLine session(String command) => admit(GuardPort.session, command);

  GuardedLine gpioRead(String role) =>
      admit(GuardPort.session, 'control gpio read ${_checkRole(role)}');

  // ---- accessory ---------------------------------------------------------

  /// An absolute write (never `toggle`) to a mapped relay channel.
  GuardedLine gpioWrite(String accessoryId, {required bool level}) {
    final a = _relay(accessoryId);
    return admit(
        GuardPort.accessory, 'control gpio write ${a.role} ${level ? 1 : 0}');
  }

  /// A capped pulse to 1 on a mapped **momentary** channel. The guard never
  /// pulses a latching channel.
  GuardedLine gpioPulse(String accessoryId) {
    final a = _relay(accessoryId);
    if (a.kind != AccessoryKind.momentary) {
      throw ConsoleRefused('$accessoryId is not momentary');
    }
    final ms = a.maxOn.inMilliseconds;
    if (ms < kMinPulse.inMilliseconds || ms > kMaxPulse.inMilliseconds) {
      throw ConsoleRefused('maxOn $ms ms out of range');
    }
    return admit(GuardPort.accessory, 'control gpio pulse ${a.role} 1 $ms');
  }

  AccessoryConfig _relay(String accessoryId) {
    final a = _map()[accessoryId];
    if (a == null) throw ConsoleRefused('$accessoryId is not mapped');
    final role = a.role;
    if (role == null) {
      throw ConsoleRefused('$accessoryId is not on a relay channel');
    }
    _checkRole(role);
    return a;
  }

  String _checkRole(String role) {
    if (!_role.hasMatch(role)) throw ConsoleRefused('bad role "$role"');
    return role;
  }

  // ---- messages ----------------------------------------------------------

  /// A broadcast of [text], sanitized; refused when nothing printable is
  /// left.
  GuardedLine send(String text) =>
      admit(GuardPort.messages, 'send ${_body(text)}');

  GuardedLine dmSend(String nodeId, String text) =>
      admit(GuardPort.messages, 'dm send ${_nodeId(nodeId)} ${_body(text)}');

  GuardedLine inboxSince(int cursor) =>
      admit(GuardPort.messages, 'inbox since ${_count(cursor)}');

  GuardedLine inboxRead(int rec) =>
      admit(GuardPort.messages, 'inbox read ${_count(rec)}');

  /// `dm receipts` (read-only) or, on the owner's tap,
  /// `dm receipts read on|off`.
  GuardedLine dmReceipts({bool? read}) => admit(GuardPort.messages,
      read == null ? 'dm receipts' : 'dm receipts read ${read ? 'on' : 'off'}');

  /// The box's favourites (read-only).
  GuardedLine favList() => admit(GuardPort.messages, 'fav');

  /// A petname on the box: 1-19 printable ASCII ([kMaxPetnameLength]).
  GuardedLine favAdd(String nodeId, String name) {
    final n = sanitizeMessage(name).text.trim();
    if (n.isEmpty || n.length > kMaxPetnameLength) {
      throw const ConsoleRefused(
          'petname must be 1-$kMaxPetnameLength characters');
    }
    return admit(GuardPort.messages, 'fav add ${_nodeId(nodeId)} $n');
  }

  GuardedLine favDel(String nodeId) =>
      admit(GuardPort.messages, 'fav del ${_nodeId(nodeId)}');

  String _body(String text) {
    final s = sanitizeMessage(text).text;
    if (s.trim().isEmpty) throw const ConsoleRefused('empty message');
    return s;
  }

  String _nodeId(String id) {
    final up = id.trim().toUpperCase();
    if (!_hex16.hasMatch(up)) throw ConsoleRefused('bad node id "$id"');
    return up;
  }

  int _count(int n) {
    if (n < 0) throw ConsoleRefused('bad record number $n');
    return n;
  }

  // ---- admin (hold-to-confirm in the UI) ---------------------------------

  /// Enrols a controller. The mask is always explicit: the firmware
  /// defaults to every category (`CTRL_CAT_ALL`) when it is left out.
  GuardedLine authAdd(String publicKeyHex, int mask) {
    final pk = publicKeyHex.trim().toUpperCase();
    if (!_hex64.hasMatch(pk)) throw const ConsoleRefused('bad public key');
    if (mask <= 0 || mask > 0xFF) throw ConsoleRefused('bad mask $mask');
    return admit(GuardPort.admin, 'control auth add $pk $mask');
  }

  GuardedLine authSet(String controllerId, {required bool enabled}) => admit(
      GuardPort.admin,
      'control auth ${enabled ? 'enable' : 'disable'} '
      '${_nodeId(controllerId)}');

  GuardedLine authRemove(String controllerId) =>
      admit(GuardPort.admin, 'control auth rm ${_nodeId(controllerId)}');

  /// Settings › Devices › Relay box › Click test: a 300 ms pulse on a
  /// declared relay (parked only; the caller checks).
  GuardedLine clickTest(String role) =>
      admit(GuardPort.admin, 'control gpio pulse ${_checkRole(role)} 1 300');
}
