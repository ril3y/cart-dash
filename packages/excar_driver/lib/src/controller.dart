import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:excar_protocol/excar_protocol.dart';
import 'package:excar_protocol/tuning_write.dart';
import 'package:excar_tables/excar_tables.dart';

import 'blocks.dart';
import 'faults.dart';
import 'identity.dart';
import 'serial_link.dart';

/// Queue lane of a transaction. Strictly one transaction is on the wire at a
/// time; waiting ones are picked [live] first, then [slow], then [bulk].
enum TxLane { live, slow, bulk }

/// How the controller reads memory on this connection. Spec 4.2 allows only
/// READMEM and READMEM_EX (no READVAR, no GETINFOBRIEF).
enum ReadMode {
  /// READMEM (16-bit address); not refused by the unknown-firmware probe.
  readMem,

  /// READMEM_EX: READMEM refused (the CM7 firmware on the owner's cart).
  readMemEx,
}

/// The six POINTER variables the fault decoder needs.
const List<String> kPointerVars = [
  'FaultHistoryPointer',
  'AlarmHistoryPointer',
  'FaultStatusPointer',
  'AlarmStatusPointer',
  'FaultCountersPointer',
  'AlarmCountersPointer',
];

/// No valid reply within all attempts of one transaction.
class ExcarTransactionException implements Exception {
  ExcarTransactionException(this.request, this.attempts, this.lastError);
  final ReadRequest request;
  final int attempts;
  final Object? lastError;
  @override
  String toString() => 'ExcarTransactionException: no valid reply to '
      '${hexBytes(request.frame)} after $attempts attempts ($lastError)';
}

/// A bulk block read twice did not match twice in a row.
class ExcarVerifyException implements Exception {
  ExcarVerifyException(this.addr, this.size);
  final int addr;
  final int size;
  @override
  String toString() =>
      'ExcarVerifyException: 0x${addr.toRadixString(16)}+$size '
      'never read the same twice';
}

/// Timeout before the controller answered GETINFO: usually the key is not
/// fully on.
/// A link that can also carry the single narrow write
/// ([encodeTuningWrite]). Only links built with controller writes enabled
/// implement it; implementations check every frame with
/// [assertTuningWriteFrame] before sending. Everything else a link sends
/// still goes through [assertReadOnlyFrame].
abstract interface class TuningWriteLink implements SerialLink {
  Future<void> writeTuning(TuningWriteFrame f);
}

/// Reads [size] bytes at [addr] inside a guarded write's queue slot; with
/// [twice] (the default) each block is read twice and must match.
typedef SlotReader = Future<Uint8List> Function(int addr, int size,
    {bool twice});

/// [ExcarController.writeTuning]'s dispatch check said no: nothing sent.
class ExcarWriteNotDispatched implements Exception {
  ExcarWriteNotDispatched(this.frame);
  final TuningWriteFrame frame;
  @override
  String toString() => 'ExcarWriteNotDispatched($frame)';
}

/// [ExcarController.writeTuning] on a link that cannot write.
class ExcarWriteUnavailable implements Exception {
  ExcarWriteUnavailable(this.message);
  final String message;
  @override
  String toString() => 'ExcarWriteUnavailable: $message';
}

/// A tuning write got no valid reply: it may or may not have been applied.
class ExcarWriteOutcomeUnknown implements Exception {
  ExcarWriteOutcomeUnknown(this.frame, this.cause);
  final TuningWriteFrame frame;
  final Object cause;
  @override
  String toString() => 'ExcarWriteOutcomeUnknown($frame: $cause)';
}

class ExcarNoTargetException implements Exception {
  @override
  String toString() =>
      'ExcarNoTargetException: no GETINFO reply - turn the key fully on';
}

class ExcarControllerConfig {
  const ExcarControllerConfig({
    this.liveAttempts = 3,
    this.bulkAttempts = 15,
    this.responseTimeout = const Duration(milliseconds: 60),
    this.baud = 38400,
    this.knownReadModes = const {'CM7 FreeMASTER': ReadMode.readMemEx},
    this.maxConsecutiveFailures = 3,
    this.suppressEcho = false,
    this.maxChunkOverride,
    this.verifyRounds = 3,
  });

  /// Attempts per frame on the live lane (then the values go stale).
  final int liveAttempts;

  /// Attempts per frame for identify/scales/history (mcbc12 uses 15).
  final int bulkAttempts;

  /// Per-attempt wait beyond the reply's wire time.
  final Duration responseTimeout;
  final int baud;

  /// GETINFO description -> read mode to use without probing (spec 4.2:
  /// known firmware goes straight to READMEM_EX). An unknown firmware is
  /// probed once at connect: READMEM 01, and READMEM_EX 04 only when READMEM
  /// is refused with INVCMD twice in a row.
  final Map<String, ReadMode> knownReadModes;

  /// More consecutive failed transactions than this => [needsReconnect].
  final int maxConsecutiveFailures;

  /// Skip a reply frame starting with our own command byte (half-duplex
  /// echo). The FT232R is full duplex, so off.
  final bool suppressEcho;

  /// Force a smaller READMEM chunk (default cmdBuffSize - 1, i.e. 42).
  final int? maxChunkOverride;

  /// Pairs of reads tried before a verified bulk read gives up.
  final int verifyRounds;
}

class LinkStats {
  int transactions = 0;
  int attempts = 0;
  int checksumErrors = 0;
  int timeouts = 0;
  int failedTransactions = 0;
  int invCmd = 0;
  int verifyMismatches = 0;

  /// Bytes discarded while draining after a timed-out attempt (a reply that
  /// arrived too late for its own request).
  int lateBytesDropped = 0;

  Map<String, int> toJson() => {
        'transactions': transactions,
        'attempts': attempts,
        'checksum_errors': checksumErrors,
        'timeouts': timeouts,
        'failed_transactions': failedTransactions,
        'invcmd': invCmd,
        'verify_mismatches': verifyMismatches,
        'late_bytes_dropped': lateBytesDropped,
      };

  @override
  String toString() => 'LinkStats(${toJson()})';
}

/// Summary after [ExcarController.connect].
class ExcarInfo {
  const ExcarInfo(this.board, this.identity, this.table, this.scales,
      this.pointers, this.readMode);
  final BoardInfo board;
  final ExcarIdentity identity;
  final String table;

  /// SCALE variable raw values keyed without the `U16` prefix.
  final Map<String, int> scales;
  final Map<String, int> pointers;
  final ReadMode readMode;
}

/// FreeMASTER client for the EXCAR controller: reads, plus the one reviewed
/// tuning write ([TuningWriteLink]) in a writes build (docs/safety.md).
///
/// Port of `bintelli-excar/python/excar/controller.py` + `session.py`:
/// - read mode: known firmware goes straight to READMEM_EX; an unknown one
///   is probed once at connect with READMEM, falling back to READMEM_EX
///   (latched for the connection) with two hardening rules from the design
///   spec: an INVCMD only counts when it repeats on an immediate resend (two
///   bit flips can forge one), and the mode is frozen after [connect] (a
///   mid-session INVCMD is an error, never a mode change). There is no
///   READVAR path (spec 4.2 whitelist: C0, 01, 04);
/// - every frame retried on timeout / bad checksum (15x bulk, 3x live), the
///   identical bytes resent, nothing repaired;
/// - READMEM chunked to cmdBuffSize-1, halved on buffer-size errors;
/// - bulk blocks (identity, scales, pointers, fault blocks) read twice and
///   required to match.
///
/// There is no write method. Every outgoing frame is built by
/// `excar_protocol`'s whitelisted encoder and re-checked by
/// [assertReadOnlyFrame] immediately before it is written.
class ExcarController {
  ExcarController(this.link, this.tables,
      {this.config = const ExcarControllerConfig()});

  final SerialLink link;
  final ExcarTableStore tables;
  final ExcarControllerConfig config;
  final LinkStats stats = LinkStats();

  BoardInfo? info;
  ExcarIdentity? identity;
  VarTable? table;
  FaultTable? faultTable;

  /// `U16<Name>` -> raw value of every SCALE variable (formula inputs).
  final Map<String, num> scales = {};
  final Map<String, int> pointers = {};

  // Latch (per connection).
  bool _readMemExLatch = false;
  bool _modeFrozen = false;
  int _consecutiveFailures = 0;

  /// Expected length of a request whose attempt timed out. Its reply may
  /// still arrive; replies carry no address, so it would be taken for the
  /// next request's reply. Set => drain before the next write.
  int? _lateReplyLength;

  /// Most quiet windows one drain waits through before giving up.
  static const int _maxDrainWindows = 4;

  final _queue = _TxQueue();

  ReadMode get readMode =>
      _readMemExLatch ? ReadMode.readMemEx : ReadMode.readMem;

  /// True once more than [ExcarControllerConfig.maxConsecutiveFailures]
  /// transactions in a row failed: close, reopen and re-identify.
  bool get needsReconnect =>
      _consecutiveFailures > config.maxConsecutiveFailures;

  bool get _be => info?.bigEndian ?? false;
  bool get _forceEx => info?.forceExtended ?? false;

  /// Largest READMEM payload: comm buffer minus the status byte (42 here),
  /// rounded down to the bus width.
  int get maxChunk {
    final o = config.maxChunkOverride;
    if (o != null) return o;
    final i = info;
    if (i == null || i.cmdBuffSize <= 1) return 32;
    var n = i.cmdBuffSize - 1;
    if (n > 255) n = 255;
    final w = i.dataBusWidth < 1 ? 1 : i.dataBusWidth;
    return n - n % w;
  }

  // ---------------------------------------------------------------- wire --

  Duration _attemptTimeout(int expectedLen) {
    // Reply wire time (10 bits per byte, worst case every byte stuffed).
    final bytes = 3 + 2 * expectedLen;
    final wireUs = bytes * 10 * 1000000 ~/ config.baud;
    return config.responseTimeout + Duration(microseconds: wireUs);
  }

  /// One request, retried up to [attempts] times on timeout or bad checksum.
  /// Error statuses are returned, not thrown (callers decide).
  Future<ExcarResponse> transact(ReadRequest req,
      {TxLane lane = TxLane.bulk, int? attempts}) {
    final n = attempts ??
        (lane == TxLane.live ? config.liveAttempts : config.bulkAttempts);
    return _queue.run(lane, () => _transactNow(req, n));
  }

  Future<ExcarResponse> _transactNow(ReadRequest req, int attempts) async {
    // Belt and braces: the encoder already refused non-whitelisted opcodes.
    assertReadOnlyFrame(req.frame);
    stats.transactions++;
    Object? lastErr;
    for (var a = 0; a < attempts; a++) {
      stats.attempts++;
      await _drainLateReply();
      await link.flush();
      await link.write(req.frame);
      final reader = ResponseReader(req.expectedLength,
          suppressEchoOf: config.suppressEcho ? req.cmd : null);
      final sw = Stopwatch()..start();
      final limit = _attemptTimeout(req.expectedLength);
      try {
        ExcarResponse? r;
        while (r == null && sw.elapsed < limit) {
          final chunk = await link.read(timeout: limit - sw.elapsed);
          if (chunk.isNotEmpty) r = reader.feed(chunk);
        }
        if (r != null) {
          _consecutiveFailures = 0;
          if (r.isInvCmd) stats.invCmd++;
          return r;
        }
        stats.timeouts++;
        _lateReplyLength = req.expectedLength;
        lastErr = TimeoutException('no reply', limit);
      } on ChecksumException catch (e) {
        stats.checksumErrors++;
        lastErr = e;
      }
    }
    stats.failedTransactions++;
    _consecutiveFailures++;
    throw ExcarTransactionException(req, attempts, lastErr);
  }

  /// After a timeout: read and discard until the line has been quiet for one
  /// full reply time of the timed-out request (bounded), so a late reply is
  /// never decoded as the answer to a different request. Free on the normal
  /// path (nothing timed out).
  Future<void> _drainLateReply() async {
    final len = _lateReplyLength;
    if (len == null) return;
    _lateReplyLength = null;
    final quiet = _attemptTimeout(len);
    for (var i = 0; i < _maxDrainWindows; i++) {
      final junk = await link.read(timeout: quiet);
      if (junk.isEmpty) return;
      stats.lateBytesDropped += junk.length;
    }
  }

  /// INVCMD only counts when an immediate resend gets INVCMD again.
  /// Returns null when confirmed, else the resend's response.
  Future<ExcarResponse?> _confirmInvCmd(ReadRequest req, TxLane lane) async {
    final again = await transact(req, lane: lane);
    return again.isInvCmd ? null : again;
  }

  // ------------------------------------------------- the one write ------

  /// Sends one tuning write ([encodeTuningWrite]: the TFW-P0301 parameters in `kTuningTargets`,
  /// RAM only) and returns the controller's reply (status only; check
  /// [ExcarResponse.ok], INVCMD means nothing was written).
  ///
  /// - Only over a [TuningWriteLink] (a link built with writes enabled);
  ///   otherwise [ExcarWriteUnavailable] and nothing is sent.
  /// - Serialized with every read on the queue (bulk lane), one attempt:
  ///   never resent. A timeout throws [ExcarWriteOutcomeUnknown] because the
  ///   value may or may not have been applied; the caller must read back.
  /// - [beforeSend] runs inside the same queue slot, right before the frame
  ///   goes out, with a [SlotReader] that reads memory directly (nothing
  ///   else can interleave). It is where the caller's final interlock check
  ///   lives; throwing from it aborts with nothing sent.
  /// - Any failure once the frame has started going out (transport error,
  ///   timeout, bad checksum) is [ExcarWriteOutcomeUnknown]: never resent.
  /// - Only INVCMD is evidence the command was not executed; other error
  ///   statuses leave the outcome to a read-back.
  ///
  /// Order inside the slot: link preparation (drain a late reply, flush),
  /// then [beforeSend], then the synchronous [dispatchCheck] with no await
  /// between it and the frame going out (a false sends nothing and throws
  /// [ExcarWriteNotDispatched]). Time and lifecycle can still move during
  /// awaited work, so the last word is the synchronous check.
  Future<ExcarResponse> writeTuning(TuningWriteFrame f,
      {Future<void> Function(SlotReader read)? beforeSend,
      bool Function()? dispatchCheck}) {
    final l = link;
    if (l is! TuningWriteLink) {
      return Future.error(ExcarWriteUnavailable('link cannot write'));
    }
    return _queue.run(TxLane.bulk, () async {
      assertTuningWriteFrame(f.bytes);
      await _drainLateReply();
      await l.flush();
      if (beforeSend != null) await beforeSend(_slotRead);
      if (dispatchCheck != null && !dispatchCheck()) {
        throw ExcarWriteNotDispatched(f);
      }
      stats.transactions++;
      stats.attempts++;
      try {
        await l.writeTuning(f);
        final reader = ResponseReader(0,
            suppressEchoOf: config.suppressEcho ? cmdWriteMemEx : null);
        final sw = Stopwatch()..start();
        final limit = _attemptTimeout(0);
        ExcarResponse? r;
        while (r == null && sw.elapsed < limit) {
          final chunk = await l.read(timeout: limit - sw.elapsed);
          if (chunk.isNotEmpty) r = reader.feed(chunk);
        }
        if (r == null) {
          stats.timeouts++;
          _lateReplyLength = 0;
          throw TimeoutException('no reply', limit);
        }
        _consecutiveFailures = 0;
        if (r.isInvCmd) stats.invCmd++;
        return r;
      } on Object catch (e) {
        if (e is ChecksumException) stats.checksumErrors++;
        stats.failedTransactions++;
        throw ExcarWriteOutcomeUnknown(f, e);
      }
    });
  }

  /// Runs [body] in one queue slot (bulk lane): its reads, through the
  /// [SlotReader], are back to back with nothing else on the wire, so a set
  /// of samples is as close together as the link allows.
  Future<T> inSlot<T>(Future<T> Function(SlotReader read) body) =>
      _queue.run(TxLane.bulk, () => body(_slotRead));

  /// A memory read inside the current queue slot (for [writeTuning]'s
  /// beforeSend): no queueing, the connection's frozen read mode, each block
  /// read twice and required to match.
  Future<Uint8List> _slotRead(int addr, int size, {bool twice = true}) async {
    Future<Uint8List> once() async {
      final out = BytesBuilder(copy: false);
      var a = addr, left = size;
      final width = (info?.dataBusWidth ?? 1) < 1 ? 1 : info!.dataBusWidth;
      while (left > 0) {
        final n = maxChunk < left ? maxChunk : left;
        final ext = _readMemExLatch || a > 0xFFFF || _forceEx;
        final r = await _transactNow(
            buildReadMem(a, n, extended: ext, bigEndian: _be),
            config.bulkAttempts);
        if (!r.ok) throw TargetStatusException(r.status);
        if (r.data.length != n) {
          throw ExcarProtocolException('reply ${r.data.length} B, expected $n');
        }
        out.add(r.data);
        a += n ~/ width;
        left -= n;
      }
      return out.toBytes();
    }

    final first = await once();
    if (!twice) return first;
    final second = await once();
    if (!_same(first, second)) {
      stats.verifyMismatches++;
      throw ExcarVerifyException(addr, size);
    }
    return second;
  }

  // ---------------------------------------------------------- reads --------

  Future<BoardInfo> getInfo({int? attempts}) async {
    final ExcarResponse r;
    try {
      r = await transact(buildGetInfo(), attempts: attempts);
    } on ExcarTransactionException catch (e) {
      if (e.lastError is TimeoutException) throw ExcarNoTargetException();
      rethrow;
    }
    if (!r.ok) throw TargetStatusException(r.status);
    final i = BoardInfo.parse(r.data);
    info = i;
    final known = config.knownReadModes[i.description];
    if (known != null && !_modeFrozen) _applyMode(known);
    return i;
  }

  void _applyMode(ReadMode m) => _readMemExLatch = m == ReadMode.readMemEx;

  /// Memory read (Python `read_mem`): chunked, READMEM -> READMEM_EX fallback,
  /// chunk halved on buffer-size errors (floor 8).
  Future<Uint8List> readMem(int addr, int size,
      {TxLane lane = TxLane.bulk, int? chunk}) async {
    final out = BytesBuilder(copy: false);
    var c = chunk ?? maxChunk;
    final width = (info?.dataBusWidth ?? 1) < 1 ? 1 : info!.dataBusWidth;
    while (size > 0) {
      final n = c < size ? c : size;
      final ext = _readMemExLatch || addr > 0xFFFF || _forceEx;
      final req = buildReadMem(addr, n, extended: ext, bigEndian: _be);
      var r = await transact(req, lane: lane);
      if (r.isInvCmd && !ext && !_modeFrozen) {
        final again = await _confirmInvCmd(req, lane);
        if (again == null) {
          _readMemExLatch = true;
          continue;
        }
        r = again;
      }
      if (kBufferStatuses.contains(r.status) && c > 8) {
        c ~/= 2;
        continue;
      }
      if (!r.ok) throw TargetStatusException(r.status);
      if (r.data.length != n) {
        throw ExcarProtocolException('reply ${r.data.length} B, expected $n');
      }
      out.add(r.data);
      addr += n ~/ width;
      size -= n;
    }
    return out.toBytes();
  }

  /// Reads a block twice and requires byte equality (weak checksum: two
  /// compensating bit flips pass it). Retries up to `verifyRounds` pairs.
  Future<Uint8List> readMemVerified(int addr, int size,
      {TxLane lane = TxLane.bulk}) async {
    var prev = await readMem(addr, size, lane: lane);
    for (var i = 0; i < config.verifyRounds * 2; i++) {
      final next = await readMem(addr, size, lane: lane);
      if (_same(prev, next)) return next;
      stats.verifyMismatches++;
      prev = next;
    }
    throw ExcarVerifyException(addr, size);
  }

  static bool _same(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  // --------------------------------------------------------- session -------

  /// GETINFO, identity, table, scales, pointers, fault table. Afterwards the
  /// read mode is frozen for this connection.
  Future<ExcarInfo> connect({String? tableOverride}) async {
    _modeFrozen = false;
    final i = await getInfo();
    final id = await identify();
    await loadTable(tableOverride ?? id.table);
    _modeFrozen = true;
    return ExcarInfo(
      i,
      id,
      table!.name,
      {for (final e in scales.entries) e.key.substring(3): e.value.toInt()},
      Map.of(pointers),
      readMode,
    );
  }

  /// Identity block (FWID/FWVer select the table), read twice and required
  /// to match. For an unknown firmware the first READMEM of this block is
  /// the read-mode probe (READMEM, then READMEM_EX on a confirmed INVCMD).
  Future<ExcarIdentity> identify() async {
    if (info == null) await getInfo();
    final block = await readMemVerified(kIdentityAddr, kIdentitySize);
    return identity = ExcarIdentity.fromBlock(block, bigEndian: _be);
  }

  /// Loads the variable + fault tables and reads every SCALE and POINTER
  /// variable (raw values; the vendor tool substitutes raw SCALE values into
  /// formulas as `U16<Name>`).
  Future<VarTable> loadTable(String name) async {
    final t = await tables.varTable(name);
    table = t;
    faultTable = await tables.faultTable(name);
    final scaleVars = t.bySpecial('SCALE');
    final ptrVars = [
      for (final n in kPointerVars)
        if (t.contains(n)) t[n]
    ];
    final raw = await readMany([...scaleVars, ...ptrVars], verified: true);
    scales
      ..clear()
      ..addAll({for (final v in scaleVars) 'U16${v.name}': raw[v.name]!});
    pointers
      ..clear()
      ..addAll({for (final v in ptrVars) v.name: raw[v.name]!});
    return t;
  }

  /// Raw values for many variables in as few READMEM transactions as
  /// possible (Python `read_many`).
  Future<Map<String, int>> readMany(Iterable<VarDef> vars,
      {TxLane lane = TxLane.bulk, bool verified = false}) async {
    final out = <String, int>{};
    for (final b in planBlocks(vars, maxChunk)) {
      final data = verified
          ? await readMemVerified(b.start, b.size, lane: lane)
          : await readMem(b.start, b.size, lane: lane);
      decodeBlock(b, data, out);
    }
    return out;
  }

  /// Unpacks every member of [b] from [data] into [out].
  void decodeBlock(ReadBlock b, Uint8List data, Map<String, int> out) {
    for (final v in b.vars) {
      out[v.name] = v.unpack(data, v.addr - b.start, _be);
    }
  }

  /// Named variables -> raw values.
  Future<Map<String, int>> readRaw(List<String> names,
          {TxLane lane = TxLane.bulk}) =>
      readMany([for (final n in names) _table[n]], lane: lane);

  /// Named variables -> scaled values (Python `read_records` values).
  Future<Map<String, num>> readValues(List<String> names,
      {TxLane lane = TxLane.bulk}) async {
    final raw = await readRaw(names, lane: lane);
    return {for (final n in names) n: _table[n].scaled(raw[n]!, scales)};
  }

  VarTable get _table {
    final t = table;
    if (t == null) throw StateError('connect() first');
    return t;
  }

  // ---------------------------------------------------------- faults -------

  /// Active masks (two u32, each read twice), history (256 B) and
  /// counters (128 B), for faults and alarms. All read on the bulk lane and
  /// verified twice.
  Future<ExcarFaults> readFaults() async {
    return ExcarFaults(
        await _faultSet(alarms: false), await _faultSet(alarms: true));
  }

  Future<FaultSet> _faultSet({required bool alarms}) async {
    final ft = faultTable;
    if (ft == null) throw StateError('connect() first');
    int ptr(String n) {
      final p = pointers[n];
      if (p == null) throw StateError('pointer $n not loaded');
      return p;
    }

    final status = ptr(alarms ? 'AlarmStatusPointer' : 'FaultStatusPointer');
    final lo = await _verifiedU32(status);
    final hi = await _verifiedU32(status + 4);
    final hist = await readMemVerified(
        ptr(alarms ? 'AlarmHistoryPointer' : 'FaultHistoryPointer'),
        kHistorySize);
    final cnt = await readMemVerified(
        ptr(alarms ? 'AlarmCountersPointer' : 'FaultCountersPointer'),
        kCountersSize);
    return FaultSet(
      alarms: alarms,
      maskLo: lo,
      maskHi: hi,
      active: decodeActive(lo, hi, ft, alarms: alarms),
      history: decodeHistory(hist,
          voltageScale: scales['U16VoltageScale'] ?? 1,
          currentScale: scales['U16CurrentScale'] ?? 1,
          rpmScale: scales['U16RpmScale'] ?? 1),
      counters: decodeCounters(cnt),
      table: ft,
      swId: identity?.swId,
    );
  }

  Future<int> _verifiedU32(int addr) async {
    for (var i = 0; i < config.verifyRounds; i++) {
      final a = await readMem(addr, 4);
      final b = await readMem(addr, 4);
      if (_same(a, b)) {
        return ByteData.sublistView(a)
            .getUint32(0, _be ? Endian.big : Endian.little);
      }
      stats.verifyMismatches++;
    }
    throw ExcarVerifyException(addr, 4);
  }

  Future<void> close() => link.close();
}

class _TxQueue {
  final _waiting = {for (final l in TxLane.values) l: Queue<Completer<void>>()};
  bool _busy = false;

  Future<T> run<T>(TxLane lane, Future<T> Function() body) async {
    if (_busy) {
      final c = Completer<void>();
      _waiting[lane]!.add(c);
      await c.future;
    } else {
      _busy = true;
    }
    try {
      return await body();
    } finally {
      _next();
    }
  }

  void _next() {
    for (final l in TxLane.values) {
      final q = _waiting[l]!;
      if (q.isNotEmpty) {
        q.removeFirst().complete();
        return;
      }
    }
    _busy = false;
  }
}
