// Ported from BattleMesh 2.0 (BM2): battlemesh2/app/lib/transport/mock_transport.dart
// at commit c63d0f1 (read-only port for Cart Dash; see
// packages/bm2_client/README.md for what changed and why).
/// Scripted mock transport (plan §4 `MockTransport`):
///
/// "script of `Expect(cmdRegex) → Emit([Uint8List chunks], delays)` +
/// unsolicited `Inject(chunks, at)` + `injectDetach()/injectBootBanner()`.
/// Byte-exact chunk control makes tearing testable. Behind the same provider
/// it is the app's 'Demo node'."
///
/// LAYER 0, pure Dart — usable from plain `dart test` and as demo mode.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'node_transport.dart';

/// The Demo node's fictional own id (design review R1): history recorded
/// under this identity is scripted fixture traffic, and the UI quarantines
/// it so it can NEVER render as real mesh traffic in a hardware session
/// (see `convKeyVisibleFor` in `state/chat_store.dart`).
const String kDemoOwnIdHex = 'DE300DE3000000A1';

/// A scripted emission: byte [chunks] delivered in order, each preceded by
/// its delay from [delays] (default zero). Chunk boundaries are byte-exact —
/// they may tear lines, `\r\n` pairs, UTF-8 sequences, or the prompt.
class Emit {
  final List<Uint8List> chunks;

  /// Delay BEFORE each corresponding chunk. Missing entries mean zero.
  final List<Duration> delays;

  Emit(List<List<int>> chunks, {List<Duration>? delays})
    : chunks = [for (final c in chunks) Uint8List.fromList(c)],
      delays = delays ?? const [];

  /// Builds an [Emit] from [text] (UTF-8), split into [chunkSize]-byte
  /// chunks with [interChunkDelay] between them.
  factory Emit.text(
    String text, {
    int? chunkSize,
    Duration interChunkDelay = Duration.zero,
  }) {
    final bytes = utf8.encode(text);
    if (chunkSize == null || chunkSize >= bytes.length) {
      return Emit([bytes]);
    }
    final chunks = <List<int>>[];
    for (var off = 0; off < bytes.length; off += chunkSize) {
      final end = (off + chunkSize < bytes.length)
          ? off + chunkSize
          : bytes.length;
      chunks.add(bytes.sublist(off, end));
    }
    return Emit(
      chunks,
      delays: [
        for (var i = 0; i < chunks.length; i++)
          i == 0 ? Duration.zero : interChunkDelay,
      ],
    );
  }
}

/// An unsolicited emission scheduled [at] after `open()` completes
/// (plan §4: `Inject(chunks, at)`).
class Inject {
  final Emit emit;
  final Duration at;
  const Inject(this.emit, {required this.at});
}

/// One script entry: when a written command line matches [cmd], respond with
/// [response] (which should normally end in the prompt `"> "`).
class Expect {
  final RegExp cmd;
  final Emit response;

  /// When true the entry stays in the script and can match again (demo-node
  /// behavior); when false it is consumed by its first match (test scripts).
  final bool sticky;

  /// Extra emissions scheduled relative to the moment this entry matches —
  /// e.g. the `[INF][DM] Pending DM sent after key exchange` flush 3 s after
  /// a `Queued: key exchange` ack.
  final List<Inject> followUps;

  Expect(
    this.cmd,
    this.response, {
    this.sticky = false,
    this.followUps = const [],
  });
}

/// Byte-chunk-scripted fake [NodeTransport] (plan §4). Doubles as the app's
/// "Demo node" via [MockTransport.demo].
class MockTransport implements NodeTransport {
  static const String prompt = '> ';

  /// The canned boot banner (subset of the real V3 startup sequence,
  /// docs/serial-api.md §4.3), ending in a prompt.
  static const String bootBannerText =
      '=================================\r\n'
      ' BattleMesh 2.0\r\n'
      ' Version: 2.0.0\r\n'
      ' Platform: ESP32-S3\r\n'
      '=================================\r\n'
      '[OK] Radio initialized\r\n'
      '[OK] Identity initialized\r\n'
      '[OK] Protocol layer initialized\r\n'
      '[OK] DynamicNode initialized\r\n'
      '\r\n'
      '[OK] BattleMesh 2.0 started\r\n'
      '=================================\r\n'
      "Type 'help' for available commands\r\n"
      '$prompt';

  final List<Expect> _script;
  final List<Inject> _injects;

  /// Played when a written command matches no script entry (default: bare
  /// prompt, like an unknown CLI command would eventually yield).
  final Emit _onUnmatched;

  /// When true, a completed command line is echoed back (`cmd\r\n`) before
  /// its response — mirrors the real CLI so CommandRunner's echo strip is
  /// exercised (plan §5.3 "best-effort echo strip").
  final bool echoCommands;

  @override
  final TransportCaps caps;

  final _bytes = StreamController<Uint8List>.broadcast();
  final _link = StreamController<TransportLink>.broadcast();
  TransportLink _linkState = TransportLink.attached;

  final List<int> _rxCommandBuffer = [];
  final List<Timer> _timers = [];

  /// Serializes emissions so responses/injects never interleave mid-chunk.
  Future<void> _emitChain = Future<void>.value();

  bool _open = false;
  bool _closed = false;

  MockTransport({
    List<Expect> script = const [],
    List<Inject> injects = const [],
    Emit? onUnmatched,
    this.echoCommands = true,
    TransportCaps? caps,
  }) : _script = List.of(script),
       _injects = List.of(injects),
       _onUnmatched = onUnmatched ?? Emit.text(prompt),
       caps =
           caps ??
           const TransportCaps(
             resetsOnOpen: true,
             name: 'Mock node',
             maxWrite: 512,
           );

  /// The app's built-in "Demo node": resets on open (plays the boot banner),
  /// answers provisioning + `peers`, acks broadcasts and DMs, demonstrates
  /// the first-contact `Queued: key exchange` → pending-flush flip, and
  /// injects unsolicited [BC]/[DM] traffic.
  ///
  /// The delays are injectable so integration tests can compress the demo
  /// timeline; the defaults are the in-app demo pacing.
  factory MockTransport.demo({
    Duration keyxFlushDelay = const Duration(seconds: 3),
    Duration bcInjectDelay = const Duration(seconds: 8),
    Duration dmInjectDelay = const Duration(seconds: 15),
  }) {
    const ownId = kDemoOwnIdHex;
    const knownPeer = 'DE300DE3000000B2'; // has our key: DM sends immediately
    const freshPeer = 'DE300DE3000000C3'; // first contact: keyx doctrine

    Emit resp(String body) => Emit.text('$body\r\n$prompt', chunkSize: 24);

    return MockTransport(
      caps: const TransportCaps(
        resetsOnOpen: true,
        name: 'Demo node',
        maxWrite: 512,
      ),
      script: [
        Expect(RegExp(r'^json on$'), resp('{"jsonMode":true}'), sticky: true),
        Expect(
          RegExp(r'^log debug$'),
          resp('Log level set to DEBUG'),
          sticky: true,
        ),
        Expect(
          RegExp(r'^identity$'),
          resp('{"nodeId":"$ownId","publicKey":"04AB12CD34EF56"}'),
          sticky: true,
        ),
        Expect(
          RegExp(r'^status$'),
          // Behavior flags included so Node Health's STATE & SCORE card is
          // demo-able (design spec D57/D67).
          resp(
            '{"state":"SYNCHRONIZED","score":87,"peers":2,'
            '"txInfraBeacon":true,"txPeerBeacon":false,"relay":true,'
            '"sleepAggressive":false,"timeSynced":true}',
          ),
          sticky: true,
        ),
        // ---- Node Health command set (design spec D64/D67): realistic,
        // in-range values (D54) mirroring the real firmware JSON shapes. ----
        Expect(
          RegExp(r'^power$'),
          resp(
            '{"usbConnected":true,"batteryMv":4012,"batteryPercent":82,'
            '"chargeTrend":"charging","smoothedMv":4008,'
            '"powerState":"MAINS","powerScore":100,"mode":"active",'
            '"sleepInhibit":1,"canSleep":false,'
            '"authority":{"power":100,"time":85,"rf":72,"uptime":60,'
            '"composite":87,"isAuthority":true}}',
          ),
          sticky: true,
        ),
        Expect(
          RegExp(r'^radio$'),
          resp(
            '{"packetsReceived":142,"packetsDropped":0,"irqCount":151,'
            '"emptyFifoCount":0,"crcErrors":2,"radioErrors":0,'
            '"timeoutCount":0,"rxRestartCount":1,"rxRestartErrors":0,'
            '"maxQueueDepth":3,"isrCount":151}',
          ),
          sticky: true,
        ),
        Expect(
          RegExp(r'^dm status$'),
          resp('{"sessions":1,"capacity":8}'),
          sticky: true,
        ),
        Expect(
          RegExp(r'^signals$'),
          resp(
            '{"published":412,"dispatched":410,"dropped":0,'
            '"listenerOverflow":0,"queueDepth":0,"queueHighWater":4,'
            '"queueSize":16,"listenerCount":3,"maxListeners":8,'
            '"listeners":[]}',
          ),
          sticky: true,
        ),
        Expect(
          RegExp(r'^peers$'),
          resp(
            '{"peers":['
            // D54: demo scores stay inside the composite 0–100 range — demo mode
            // is a design surface (was 180, out of range).
            '{"id":"$knownPeer","score":78,"rssi":-72,"delivery":92,"hasPubKey":true},'
            '{"id":"$freshPeer","score":95,"rssi":-89,"delivery":null}'
            ']}',
          ),
          sticky: true,
        ),
        Expect(RegExp(r'^send .+$'), resp('Broadcast sent'), sticky: true),
        Expect(
          RegExp('^dm send $knownPeer .+\$'),
          resp('[DM] Sent 48 bytes encrypted'),
          sticky: true,
        ),
        Expect(
          RegExp(r'^dm send [0-9A-Fa-f]{16} .+$'),
          resp('Queued: key exchange'),
          sticky: true,
          followUps: [
            Inject(
              Emit.text('[INF][DM] Pending DM sent after key exchange\r\n'),
              at: keyxFlushDelay,
            ),
          ],
        ),
      ],
      injects: [
        Inject(
          Emit.text(
            '[BC] From $freshPeer: anyone getting signal past the ridge?\r\n',
            chunkSize: 17,
          ),
          at: bcInjectDelay,
        ),
        Inject(
          Emit.text(
            '[DM] From $knownPeer: demo node checking in\r\n',
            chunkSize: 13,
          ),
          at: dmInjectDelay,
        ),
        // Inbound GEO share (D74 wire grammar) so the coordinate chip is
        // demo-visible without real hardware. Coordinates are on the demo
        // island; body must satisfy kGeoPattern exactly.
        Inject(
          Emit.text(
            '[DM] From $knownPeer: GEO 18.33421,-64.89312 +/-12m\r\n',
            chunkSize: 19,
          ),
          at: dmInjectDelay + const Duration(seconds: 4),
        ),
      ],
    );
  }

  @override
  Stream<Uint8List> get bytes => _bytes.stream;

  @override
  Stream<TransportLink> get link => _link.stream;

  /// Current link state (test convenience).
  TransportLink get linkState => _linkState;

  void _setLink(TransportLink state) {
    _linkState = state;
    if (!_link.isClosed) _link.add(state);
  }

  @override
  Future<void> open() async {
    if (_closed) throw const OpenFailed('mock transport closed');
    if (_open) return;
    _setLink(TransportLink.opening);
    _open = true;
    _setLink(TransportLink.open);
    if (caps.resetsOnOpen) {
      // The DTR pulse through the bridge reboots the node: boot banner.
      _enqueueEmit(Emit.text(bootBannerText, chunkSize: 32));
    }
    for (final inject in _injects) {
      _timers.add(Timer(inject.at, () => _enqueueEmit(inject.emit)));
    }
  }

  @override
  Future<void> write(Uint8List data) async {
    if (!_open) throw const PortGone('write on closed mock port');
    if (data.length > caps.maxWrite) {
      throw WriteFailed(
        'write of ${data.length} B exceeds maxWrite ${caps.maxWrite}',
      );
    }
    for (final byte in data) {
      if (byte == 0x0D || byte == 0x0A) {
        final line = utf8.decode(_rxCommandBuffer, allowMalformed: true);
        _rxCommandBuffer.clear();
        if (line.isNotEmpty || byte == 0x0D) _onCommand(line);
      } else {
        _rxCommandBuffer.add(byte);
      }
    }
  }

  void _onCommand(String command) {
    if (echoCommands) _enqueueEmit(Emit.text('$command\r\n'));
    for (var i = 0; i < _script.length; i++) {
      final entry = _script[i];
      if (entry.cmd.hasMatch(command)) {
        if (!entry.sticky) _script.removeAt(i);
        _enqueueEmit(entry.response);
        for (final followUp in entry.followUps) {
          _timers.add(Timer(followUp.at, () => _enqueueEmit(followUp.emit)));
        }
        return;
      }
    }
    _enqueueEmit(_onUnmatched);
  }

  /// Emits [emit] on the byte stream as unsolicited traffic — e.g. an
  /// inbound `[BC] From …` line arriving mid-response in a test.
  void inject(Emit emit) => _enqueueEmit(emit);

  /// Simulates a cable yank: [PortGone] on the byte stream, link → detached.
  /// A later [open] succeeds again (re-attach path, plan §5.3).
  void injectDetach() {
    if (!_open) return;
    _open = false;
    _cancelTimers();
    _setLink(TransportLink.detached);
    if (!_bytes.isClosed) _bytes.addError(const PortGone('mock detach'));
  }

  /// Simulates a mid-session node reboot: plays the boot banner as
  /// unsolicited bytes (any state + BootBanner → BOOT_WAIT, plan §5.3).
  void injectBootBanner() {
    _enqueueEmit(Emit.text(bootBannerText, chunkSize: 32));
  }

  void _enqueueEmit(Emit emit) {
    _emitChain = _emitChain.then((_) async {
      for (var i = 0; i < emit.chunks.length; i++) {
        final delay = i < emit.delays.length ? emit.delays[i] : Duration.zero;
        if (delay > Duration.zero) await Future<void>.delayed(delay);
        if (_closed ||
            _bytes.isClosed ||
            !_open && _linkState == TransportLink.detached) {
          return;
        }
        _bytes.add(emit.chunks[i]);
      }
    });
  }

  void _cancelTimers() {
    for (final t in _timers) {
      t.cancel();
    }
    _timers.clear();
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _open = false;
    _cancelTimers();
    _setLink(TransportLink.detached);
    await _bytes.close();
    await _link.close();
  }
}
