import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:excar_protocol/excar_protocol.dart';
import 'package:excar_tables/excar_tables.dart';

import 'blocks.dart';
import 'faults.dart';
import 'identity.dart';
import 'serial_link.dart';

/// Queue lane of a transaction. Strictly one transaction is on the wire at a
/// time; waiting ones are picked [live] first, then [slow], then [bulk].
enum TxLane { live, slow, bulk }

/// How the controller reads memory on this connection.
enum ReadMode {
  /// READVAR (16-bit address); not yet refused.
  readVar,

  /// READVAR_EX: the short form was refused.
  readVarEx,

  /// READMEM: both READVAR forms refused.
  readMem,

  /// READMEM_EX: READMEM refused too (the CM7 firmware on the owner's cart).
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
  /// known firmware goes straight to READMEM_EX). Empty map = always probe
  /// READVAR -> READVAR_EX -> READMEM -> READMEM_EX like mcbc12.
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

  Map<String, int> toJson() => {
        'transactions': transactions,
        'attempts': attempts,
        'checksum_errors': checksumErrors,
        'timeouts': timeouts,
        'failed_transactions': failedTransactions,
        'invcmd': invCmd,
        'verify_mismatches': verifyMismatches,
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

/// Read-only FreeMASTER client for the EXCAR controller.
///
/// Port of `bintelli-excar/python/excar/controller.py` + `session.py`:
/// - fallback chain READVAR -> READVAR_EX -> READMEM -> READMEM_EX, each
///   refusal latched for the connection (mcbc12 latch bits at this+972), with
///   two hardening rules from the design spec: an INVCMD only counts when it
///   repeats on an immediate resend (two bit flips can forge one), and the
///   mode is frozen after [connect] (a mid-session INVCMD is an error, never
///   a mode change);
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

  // Latches (per connection).
  bool _readVarExLatch = false;
  bool _noReadVar = false;
  bool _readMemExLatch = false;
  bool _modeFrozen = false;
  int _consecutiveFailures = 0;

  final _queue = _TxQueue();

  ReadMode get readMode {
    if (_noReadVar || (info?.noFastReadVar ?? false)) {
      return _readMemExLatch ? ReadMode.readMemEx : ReadMode.readMem;
    }
    return _readVarExLatch ? ReadMode.readVarEx : ReadMode.readVar;
  }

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

  /// INVCMD only counts when an immediate resend gets INVCMD again.
  /// Returns null when confirmed, else the resend's response.
  Future<ExcarResponse?> _confirmInvCmd(ReadRequest req, TxLane lane) async {
    final again = await transact(req, lane: lane);
    return again.isInvCmd ? null : again;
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

  void _applyMode(ReadMode m) {
    _readVarExLatch = m.index >= ReadMode.readVarEx.index;
    _noReadVar = m.index >= ReadMode.readMem.index;
    _readMemExLatch = m == ReadMode.readMemEx;
  }

  /// Variable read with the mcbc12 fallback chain (Python `read_var`).
  Future<Uint8List> readVar(int addr, int size,
      {TxLane lane = TxLane.bulk}) async {
    if (_noReadVar ||
        (info?.noFastReadVar ?? false) ||
        !const {1, 2, 4}.contains(size)) {
      return readMem(addr, size, lane: lane);
    }
    if (!_readVarExLatch && addr <= 0xFFFF && !_forceEx) {
      final req = buildReadVar(addr, size, bigEndian: _be);
      var r = await transact(req, lane: lane);
      if (r.isInvCmd) r = await _confirmInvCmd(req, lane) ?? r;
      if (!r.isInvCmd) {
        if (!r.ok) throw TargetStatusException(r.status);
        return r.data;
      }
      if (_modeFrozen) throw TargetStatusException(r.status);
      _readVarExLatch = true;
    }
    final req = buildReadVar(addr, size, extended: true, bigEndian: _be);
    var r = await transact(req, lane: lane);
    if (r.isInvCmd) r = await _confirmInvCmd(req, lane) ?? r;
    if (r.isInvCmd) {
      if (_modeFrozen) throw TargetStatusException(r.status);
      _noReadVar = true;
      return readMem(addr, size, lane: lane);
    }
    if (!r.ok) throw TargetStatusException(r.status);
    return r.data;
  }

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

  /// Identity block (FWID/FWVer select the table). The first read goes
  /// through [readVar] so an unknown target runs the full fallback probe;
  /// the 18-byte block is then read twice and must match.
  Future<ExcarIdentity> identify() async {
    if (info == null) await getInfo();
    if (!_noReadVar && !(info?.noFastReadVar ?? false)) {
      await readVar(kIdentityAddr, 2);
    }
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

  /// Active masks (Python `active`: two u32 via readVar), history (256 B) and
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
      final a = await readVar(addr, 4);
      final b = await readVar(addr, 4);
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
