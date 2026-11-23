/// FakeNode: a scripted BM2 relay box behind the [NodeTransport] seam.
///
/// Cart Dash addition (docs/specs/relay-box-and-mesh-integration.md §7). It
/// behaves like the BM2 console on the Waveshare/Heltec relay box closely
/// enough for the session, the accessory service and the Messages logic to
/// be tested without hardware, and it backs `relay=sim` in the app:
///
/// - a console line reader that keeps its partial line across a detach
///   (as BM2's `ConsoleLineReader` does), ends a line on CR or LF, treats
///   BS/DEL as editing keys and echoes each completed line;
/// - the `"> "` prompt, `json on|off`, `log`, `identity`, `status`,
///   `peers`, `ble` (off / PIN set / open), `inbox since|read`, `send`,
///   `dm send`, `control auth *` and `control send`;
/// - `control gpio list|read|write|toggle|pulse` for `RELAY_1..6` on GPIO
///   1, 2, 41, 42, 45, 46 with the firmware's reply shapes (JSON for `list`
///   and `read`, prose for the rest), the `PIN_BUSY` prose line, a write
///   that cancels an armed pulse, a console pulse that reverts to the level
///   it read, a remote pulse that always ends at 0, and 8 pulse timers.
///
/// Fault knobs: injected lines, received messages and receipts, BLE client
/// connect/disconnect, restart (banner, all relays 0, inbox cleared),
/// spliced and torn log lines, slow replies, detach (also mid-write), a
/// restart between a command and the next, remote (mesh) writes and pulses,
/// and a busy port. Wire shapes follow the BM2 firmware sources
/// (`cli/commands/ControlCommand.h`, `InboxCommand.h`, `BleCommand.h`) and
/// the bench session of 2026-10-27.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../transport/node_transport.dart';

/// The BLE console posture `ble` reports.
enum FakeBle {
  /// BLE down (mode off, or not advertising because no PIN is set).
  off,

  /// A static passkey is set: bonded LESC links only.
  pinSet,

  /// Advertising with no PIN: the whole console to anyone in range.
  open,
}

/// One enrolled controller (`control auth list`).
class FakeController {
  FakeController(this.id, this.fingerprint, this.mask, {this.enabled = true});
  final String id;
  final String fingerprint;
  final int mask;
  bool enabled;
}

class _Record {
  _Record(this.rec, this.from, this.seq, this.dm, this.text, this.rxMs);
  final int rec;
  final String from;
  final int seq;
  final bool dm;
  final String text;
  final int rxMs;
  bool read = false;
}

class _Pulse {
  _Pulse(this.timer, this.revertTo);
  final Timer timer;
  final int revertTo;
}

/// A scripted BM2 node. See the library doc.
class FakeNode implements NodeTransport {
  FakeNode({
    this.nodeId = 'CA27DA5B0C5E0001',
    this.publicKey =
        '9F3C2A7B5D1E4F60718293A4B5C6D7E8F90A1B2C3D4E5F60718293A4B5C6D7E8',
    Map<String, int>? roles,
    this.ble = FakeBle.pinSet,
    this.outChunk = 64,
    Random? tear,
    this.replyDelay = Duration.zero,
    this.echo = true,
    this.bannerOnOpen = false,
    String name = 'FakeNode (USB)',
    int maxWrite = 512,
  }) : roles = roles ?? Map.of(relayPins),
       _tear = tear,
       caps = TransportCaps(
         resetsOnOpen: false,
         name: name,
         maxWrite: maxWrite,
       ) {
    for (final r in this.roles.keys) {
      levels[r] = 0;
    }
  }

  /// Like the box behind BLE NUS: notifications of `min(mtu-3, 180)` bytes,
  /// torn at random lengths when [tear] is given, writes of `mtu-3`.
  factory FakeNode.nus({int mtu = 247, Random? tear, FakeBle? ble}) => FakeNode(
    outChunk: min(mtu - 3, 180),
    tear: tear,
    ble: ble ?? FakeBle.pinSet,
    name: 'FakeNode (BLE)',
    maxWrite: mtu - 3,
  );

  /// The relay board's declared roles (board.cpp, bench 2026-10-27).
  static const Map<String, int> relayPins = {
    'RELAY_1': 1,
    'RELAY_2': 2,
    'RELAY_3': 41,
    'RELAY_4': 42,
    'RELAY_5': 45,
    'RELAY_6': 46,
  };

  /// `MAX_PULSE_TIMERS` (GpioPulse.h).
  static const int maxPulseTimers = 8;

  /// `ConsoleLineReader` line limit.
  static const int maxLine = 576;

  /// The box inbox (RAM ring, board.cpp).
  static const int inboxCapacity = 32;

  final String nodeId;
  final String publicKey;

  /// Declared GPIO roles: name -> pin.
  final Map<String, int> roles;

  /// Pin levels by role (what `control gpio read` reports).
  final Map<String, int> levels = {};

  FakeBle ble;

  /// Bytes per delivered chunk (USB full-speed packets are 64).
  int outChunk;
  final Random? _tear;

  /// Delay before each reply (the CLI task polls every 100 ms).
  Duration replyDelay;

  /// Echo each completed line before its reply, like the real CLI.
  final bool echo;

  /// Print the boot banner whenever the port opens (a board that resets on
  /// open; the native-USB relay box does not).
  final bool bannerOnOpen;

  @override
  final TransportCaps caps;

  /// Every console line the node executed, in order.
  final List<String> commands = [];

  /// Every byte written to the node, in order (the preamble included).
  final List<int> written = [];

  /// Peers `peers` reports (16-hex id -> score).
  final Map<String, int> peers = {'89E23971C06E3B42': 88};

  /// Enrolled controllers (`control auth list`).
  final List<FakeController> controllers = [];

  /// Another app holds the port: [open] fails.
  bool busy = false;

  /// Log lines are printed before every reply (harmless: the classifier
  /// routes them away).
  bool spliceLogLines = false;

  /// The next reply line is torn in two by a log line printed from another
  /// task (a "torn render"), once.
  bool tearNextReply = false;

  /// After executing the next command matching this, the box restarts
  /// instead of replying (e.g. a brownout between a write and its read).
  RegExp? restartAfter;

  /// Detach after this many more bytes have been written (mid-command).
  int? detachAfterBytes;

  /// The box stops answering while its USB port stays open (a wedged
  /// console): writes are taken and dropped, nothing comes back.
  bool deaf = false;

  bool json = false;
  String logLevel = 'info';

  /// DMs to these peers queue on the box for a key exchange
  /// (`{"sent":false,"queued":true}`) until [flushPending].
  final Set<String> keyExchangeWith = {};

  /// Sends get seq 0 (receipts off on the box: never tracked).
  bool untrackedSends = false;

  /// `dm receipts read on|off`.
  bool readReceipts = false;

  /// The box's favourites (`fav`), id -> name.
  final Map<String, String> favourites = {};

  int _pendingDms = 0;

  final _bytes = StreamController<Uint8List>.broadcast();
  final _link = StreamController<TransportLink>.broadcast();
  TransportLink _state = TransportLink.attached;
  final List<int> _line = [];
  final Map<String, _Pulse> _pulses = {};
  final List<_Record> _inbox = [];
  int _highWater = 0;
  int _counter = 0;
  int _seq = 1000;
  int _restarts = 0;
  final Stopwatch _uptime = Stopwatch()..start();

  @override
  Stream<Uint8List> get bytes => _bytes.stream;

  @override
  Stream<TransportLink> get link => _link.stream;

  TransportLink get linkState => _state;
  bool get isOpen => _state == TransportLink.open;

  /// The unexecuted partial line the console holds (survives a detach).
  String get partialLine => latin1.decode(_line);

  /// Restarts so far.
  int get restarts => _restarts;

  /// Pulses armed now, by role.
  Iterable<String> get armedPulses => _pulses.keys;

  /// Inbox records the node holds.
  int get inboxCount => _inbox.length;
  int get highWater => _highWater;

  void _setLink(TransportLink s) {
    _state = s;
    if (!_link.isClosed) _link.add(s);
  }

  // ---- NodeTransport -----------------------------------------------------

  @override
  Future<void> open() async {
    if (_state == TransportLink.detached) {
      throw const OpenFailed('relay box not attached');
    }
    if (busy) throw const OpenFailed('port busy: another app has it');
    _setLink(TransportLink.open);
    if (bannerOnOpen) _emit(_banner);
  }

  @override
  Future<void> write(Uint8List data) async {
    if (_state != TransportLink.open) throw const PortGone();
    for (final b in data) {
      final left = detachAfterBytes;
      if (left != null) {
        if (left <= 0) {
          detachAfterBytes = null;
          detach();
          throw const PortGone('detached mid-write');
        }
        detachAfterBytes = left - 1;
      }
      written.add(b);
      if (!deaf) _consume(b);
    }
  }

  @override
  Future<void> close() async {
    if (_state == TransportLink.open) _setLink(TransportLink.attached);
  }

  // ---- console -----------------------------------------------------------

  void _consume(int b) {
    switch (b) {
      case 0x08 || 0x7F:
        if (_line.isNotEmpty) _line.removeLast();
      case 0x0D || 0x0A:
        final line = latin1.decode(_line).trim();
        _line.clear();
        if (line.isEmpty) {
          if (b == 0x0D) _emit('\r\n> ');
        } else {
          _execute(line);
        }
      default:
        if (_line.length < maxLine) _line.add(b);
    }
  }

  void _execute(String line) {
    commands.add(line);
    final reply = _respond(line);
    if (reply == null) return; // the command rebooted the box
    if (restartAfter?.hasMatch(line) ?? false) {
      restartAfter = null;
      restart();
      return;
    }
    final out = StringBuffer();
    if (echo) out.write('$line\r\n');
    if (spliceLogLines) out.write('[INF][NodeTask] tick\r\n');
    for (var i = 0; i < reply.length; i++) {
      var l = reply[i];
      if (tearNextReply && l.length > 4) {
        tearNextReply = false;
        final cut = l.length ~/ 2;
        l = '${l.substring(0, cut)}\r\n[DBG][RADIO] Loop\r\n${l.substring(cut)}';
      }
      out.write('$l\r\n');
    }
    out.write('> ');
    _emit(out.toString(), delay: replyDelay);
  }

  /// The reply lines for [line], or null when the box rebooted instead.
  List<String>? _respond(String line) {
    final words = line.split(RegExp(r'\s+'));
    final verb = words.first;
    String arg(int i) => i < words.length ? words[i] : '';
    switch (verb) {
      case 'json':
        json = arg(1) == 'on';
        return json ? ['{"mode":"json"}'] : ['JSON mode: off'];
      case 'log':
        if (arg(1).isNotEmpty) logLevel = arg(1);
        return json
            ? ['{"level":"$logLevel","levelNum":3,"saved":true}']
            : ['Log level: $logLevel (saved)'];
      case 'identity':
        return json
            ? ['{"publicKey":"$publicKey","nodeId":"$nodeId"}']
            : ['publicKey: $publicKey', 'nodeId: $nodeId'];
      case 'status':
        return json
            ? [
                jsonEncode({
                  'state': 'SYNCHRONIZED',
                  'score': 80,
                  'peers': peers.length,
                  'uptimeMs': _uptime.elapsedMilliseconds,
                }),
              ]
            : ['state: SYNCHRONIZED', 'score: 80'];
      case 'peers':
        final rows = [
          for (final e in peers.entries)
            {
              'nodeId': e.key,
              'score': e.value,
              'rssi': -71,
              'delivery': null,
              'hasPubKey': true,
            },
        ];
        return [
          jsonEncode({'count': rows.length, 'peers': rows}),
        ];
      case 'ble':
        if (arg(1) == 'mode') {
          // Known firmware bug (bench 2026-10-27): `ble mode off` reboots.
          restart();
          return null;
        }
        return _bleLines();
      case 'control':
        return _control(words);
      case 'send':
        final text = line.substring(min(line.length, 5));
        final n = utf8.encode(text).length;
        _counter++;
        _emit(
          '[INF][DM] Broadcast sent ($n bytes, TTL=4, counter=$_counter)\r\n',
        );
        return json ? ['{"sent":true,"bytes":${n + 29}}'] : ['Sent: $text'];
      case 'dm':
        if (arg(1) == 'send') {
          final dst = arg(2).toUpperCase();
          final seq = untrackedSends ? 0 : ++_seq;
          if (keyExchangeWith.contains(dst)) {
            _pendingDms++;
            return [
              jsonEncode({
                'sent': false,
                'queued': true,
                'dst': dst,
                'seq': seq,
              }),
            ];
          }
          return json
              ? [
                  jsonEncode({'sent': true, 'dst': dst, 'seq': seq}),
                ]
              : ['[DM] Sent ${line.length} bytes encrypted seq=$seq'];
        }
        if (arg(1) == 'receipts') {
          if (arg(2) == 'read') readReceipts = arg(3) == 'on';
          return [
            jsonEncode({
              'read': readReceipts,
              'delivery': true,
              'quiet': false,
            }),
          ];
        }
        return ['{"sessions":${peers.length},"pending":$_pendingDms}'];
      case 'inbox':
        return _inboxCommand(words);
      case 'fav':
        final id = arg(2).toUpperCase();
        switch (arg(1)) {
          case 'add':
            final name = words.skip(3).join(' ');
            favourites[id] = name;
            return ['Saved $id as "$name"'];
          case 'del':
            favourites.remove(id);
            return ['Removed $id'];
        }
        return [
          jsonEncode({
            'count': favourites.length,
            'capacity': 16,
            'favorites': [
              for (final e in favourites.entries)
                {'nodeId': e.key, 'name': e.value, 'notifyLoud': false},
            ],
          }),
        ];
      case 'reboot':
        restart();
        return null;
      default:
        return ['Unknown command: $verb', "Type 'help' for available commands"];
    }
  }

  static const _openPairing =
      'unpaired (no bonding, no link encryption: the full CLI to anyone in '
      'range while advertising)';

  List<String> _bleLines() => switch (ble) {
    FakeBle.off => [
      'Name:       BM2-${nodeId.substring(12)}',
      'State:      down',
      'Mode:       off',
      'Reason:     mode off',
      'Pairing:    passkey (set)',
    ],
    FakeBle.pinSet => [
      'Name:       BM2-${nodeId.substring(12)}',
      'State:      advertising',
      'Mode:       auto',
      'Reason:     mains power',
      'Pairing:    passkey (set)',
      'Clients:    0',
    ],
    FakeBle.open => [
      'Name:       BM2-${nodeId.substring(12)}',
      'State:      advertising',
      'Mode:       on',
      'Reason:     mode on',
      'Pairing:    $_openPairing',
      'Clients:    0',
    ],
  };

  List<String> _control(List<String> w) {
    String arg(int i) => i < w.length ? w[i] : '';
    if (arg(1) == 'gpio') {
      final role = arg(3).toUpperCase();
      switch (arg(2)) {
        case 'list':
          if (!json) {
            return [
              '=== Available GPIO Roles ===',
              for (final e in roles.entries)
                '${e.key.padRight(12)} ${e.value.toString().padLeft(4)}  N   Y   N',
              'Total: ${roles.length} configured roles',
            ];
          }
          final rows = [
            for (final e in roles.entries)
              {
                'role': e.key,
                'pin': e.value,
                'input': false,
                'output': true,
                'adc': false,
              },
          ];
          return [
            jsonEncode({'count': roles.length, 'gpios': rows}),
          ];
        case 'read':
          final pin = roles[role];
          if (pin == null) {
            return json
                ? ['{"error":"Role not configured","role":"$role"}']
                : ['Role $role not configured on this board'];
          }
          final v = levels[role]!;
          return json
              ? ['{"role":"$role","pin":$pin,"value":$v}']
              : ['$role (pin $pin): $v'];
        case 'write':
          final pin = roles[role];
          final v = int.tryParse(arg(4));
          if (pin == null) return ['Role $role not configured on this board'];
          if (v != 0 && v != 1) {
            return ['Usage: control gpio write <role> <0|1>'];
          }
          _cancelPulse(role);
          levels[role] = v!;
          return ['$role (pin $pin) <- $v'];
        case 'toggle':
          final pin = roles[role];
          if (pin == null) return ['Role $role not configured on this board'];
          _cancelPulse(role);
          final was = levels[role]!;
          levels[role] = 1 - was;
          return ['$role (pin $pin): $was -> ${1 - was}'];
        case 'pulse':
          final pin = roles[role];
          final v = int.tryParse(arg(4));
          final ms = int.tryParse(arg(5));
          if (pin == null) return ['Role $role not configured on this board'];
          if ((v != 0 && v != 1) || ms == null || ms <= 0) {
            return ['Usage: control gpio pulse <role> <0|1> <duration_ms>'];
          }
          if (_pulses.containsKey(role) || _pulses.length >= maxPulseTimers) {
            return ['Pulse already active on this pin (or no free timer slot)'];
          }
          final was = levels[role]!;
          _arm(role, v!, ms, revertTo: was);
          return [
            '$role (pin $pin): $was -> $v (pulse ${ms}ms)',
            'Will auto-revert to $was after ${ms}ms',
          ];
      }
      return ['Usage: control gpio list|read|write|toggle|pulse'];
    }
    if (arg(1) == 'auth') {
      switch (arg(2)) {
        case '' || 'list':
          final rows = [
            for (final c in controllers)
              {
                'id': c.id,
                'fingerprint': c.fingerprint,
                'mask': c.mask,
                'seq': 0,
                'enabled': c.enabled,
              },
          ];
          return [
            jsonEncode({
              'count': controllers.length,
              'capacity': 8,
              'corrupt': false,
              'controllers': rows,
            }),
          ];
        case 'add':
          final key = arg(3).toUpperCase();
          final mask = int.tryParse(arg(4)) ?? 0xFF; // CTRL_CAT_ALL
          final c = FakeController(
            key.substring(0, 16),
            key.substring(0, 8),
            mask,
          );
          controllers.add(c);
          return [
            'Enrolled controller ${c.id} (mask 0x${mask.toRadixString(16)})',
          ];
        case 'rm' || 'disable' || 'enable':
          final id = arg(3).toUpperCase();
          final c = controllers.where((c) => c.id == id).firstOrNull;
          if (c == null) return ['No such controller: $id'];
          if (arg(2) == 'rm') {
            controllers.remove(c);
          } else {
            c.enabled = arg(2) == 'enable';
          }
          return ['Controller $id: ${arg(2)}'];
      }
    }
    if (arg(1) == 'send') {
      return [
        jsonEncode({
          'state': 'SENT',
          'target': arg(2).toUpperCase(),
          'token': '00000000',
          'role': arg(4).toUpperCase(),
          'tries': 1,
          'maxTries': 3,
          'status': 'pending',
          'readValue': -1,
        }),
      ];
    }
    return ['Usage: control gpio|auth|send|stats'];
  }

  List<String> _inboxCommand(List<String> w) {
    String arg(int i) => i < w.length ? w[i] : '';
    if (arg(1) == 'read') {
      final rec = int.tryParse(arg(2));
      for (final r in _inbox) {
        if (rec == null || r.rec == rec) r.read = true;
      }
      return [
        '{"result":"marked read","unread":$_unread,"count":${_inbox.length}}',
      ];
    }
    final since = arg(1) == 'since' ? int.tryParse(arg(2)) ?? 0 : 0;
    return [
      jsonEncode({
        'count': _inbox.length,
        'unread': _unread,
        'highWater': _highWater,
        'messages': [
          for (final r in _inbox.where((r) => r.rec > since))
            {
              'rec': r.rec,
              'from': r.from,
              'seq': r.seq,
              'dm': r.dm,
              'read': r.read,
              'rxMs': r.rxMs,
              'meshS': 0,
              'text': r.text,
            },
        ],
      }),
    ];
  }

  int get _unread => _inbox.where((r) => !r.read).length;

  void _arm(String role, int v, int ms, {required int revertTo}) {
    levels[role] = v;
    _pulses[role] = _Pulse(
      Timer(Duration(milliseconds: ms), () {
        _pulses.remove(role);
        levels[role] = revertTo;
      }),
      revertTo,
    );
  }

  void _cancelPulse(String role) => _pulses.remove(role)?.timer.cancel();

  // ---- output ------------------------------------------------------------

  static const String _banner =
      '\r\n=================================\r\n'
      ' BattleMesh 2.0\r\n'
      ' Version: 2.0.0-alpha\r\n'
      ' Platform: ESP32-S3\r\n'
      '=================================\r\n'
      '[OK] Radio initialized\r\n'
      '[OK] BattleMesh 2.0 started\r\n'
      "Type 'help' for available commands\r\n"
      '> ';

  void _emit(String text, {Duration delay = Duration.zero}) {
    Timer(delay, () => _deliver(text));
  }

  void _deliver(String text) {
    // With the port closed (DTR low) the firmware drops its output.
    if (_state != TransportLink.open || _bytes.isClosed) return;
    final data = utf8.encode(text);
    var off = 0;
    while (off < data.length) {
      final tear = _tear;
      final size = tear == null ? outChunk : 1 + tear.nextInt(outChunk);
      final end = min(off + size, data.length);
      _bytes.add(Uint8List.fromList(data.sublist(off, end)));
      off = end;
    }
  }

  // ---- fault knobs -------------------------------------------------------

  /// Prints [line] as asynchronous console output.
  void injectLine(String line) => _emit('$line\r\n');

  /// A message arrives over the mesh: into the inbox, and printed the way
  /// the firmware prints it (`[DM]`/`[BC] From …`, then `[EVT] INBOX.RX`).
  void receive(String from, String text, {bool dm = false}) {
    final id = from.toUpperCase();
    final r = _Record(
      ++_highWater,
      id,
      ++_seq,
      dm,
      text,
      _uptime.elapsedMilliseconds,
    );
    _inbox.add(r);
    if (_inbox.length > inboxCapacity) _inbox.removeAt(0);
    _emit(
      '[${dm ? 'DM' : 'BC'}] From $id: $text\r\n'
      '[EVT] INBOX.RX rec=${r.rec} src=${id.substring(0, 8)} '
      'len=${text.length} unread=$_unread\r\n',
    );
  }

  /// The box flushes the oldest DM it queued for a key exchange: sent, or
  /// [dropped].
  void flushPending({bool dropped = false}) {
    if (_pendingDms == 0) return;
    _pendingDms--;
    injectLine(
      dropped
          ? '[WRN][DM] Pending DM dropped: encrypted but TX failed'
          : '[INF][DM] Pending DM sent after key exchange',
    );
  }

  /// A delivery or read receipt for a DM this node sent.
  void receipt(String peer, int seq, {bool read = false}) => injectLine(
    '[EVT] DM.RECEIPT peer=${peer.toUpperCase()} seq=$seq '
    'kind=${read ? 'read' : 'delivered'}',
  );

  /// A phone connects to (or leaves) the box's BLE console.
  void bleClient({required bool connected}) => injectLine(
    connected
        ? '[BLE] client connected'
        : '[BLE] client disconnected, advertising',
  );

  /// The box restarts: every relay parked at 0, pulses and inbox gone, JSON
  /// mode off. With [reenumerate] (native USB, the default) the port goes
  /// away and comes back after [after]; otherwise the banner is printed on
  /// the open link (a board whose USB bridge survives the reset).
  void restart({
    bool reenumerate = true,
    Duration after = const Duration(milliseconds: 500),
  }) {
    _restarts++;
    for (final p in _pulses.values) {
      p.timer.cancel();
    }
    _pulses.clear();
    for (final r in roles.keys) {
      levels[r] = 0;
    }
    _inbox.clear();
    _highWater = 0;
    _pendingDms = 0;
    _line.clear();
    json = false;
    _uptime.reset();
    if (!reenumerate) {
      _emit(_banner);
      return;
    }
    if (_state == TransportLink.detached) return;
    detach();
    Timer(after, attach);
  }

  /// The cable is pulled (or BLE drops). The partial line stays.
  void detach() {
    if (_state == TransportLink.detached) return;
    _setLink(TransportLink.detached);
    if (!_bytes.isClosed) _bytes.addError(const PortGone());
  }

  /// The cable is back.
  void attach() {
    if (_state != TransportLink.detached) return;
    _setLink(TransportLink.attached);
  }

  /// A mesh CTRL `WRITE` from an enrolled controller: cancels any pulse,
  /// no cap.
  void remoteWrite(String role, int v) {
    _cancelPulse(role);
    levels[role] = v;
  }

  /// A mesh CTRL `PULSE` on a relay role: always ends at 0.
  void remotePulse(String role, int ms) {
    _cancelPulse(role);
    _arm(role, 1, ms, revertTo: 0);
  }

  Future<void> dispose() async {
    for (final p in _pulses.values) {
      p.timer.cancel();
    }
    await _bytes.close();
    await _link.close();
  }
}
