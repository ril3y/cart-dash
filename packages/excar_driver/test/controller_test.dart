import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:excar_driver/excar_driver.dart';
import 'package:excar_driver/io.dart';
import 'package:excar_protocol/excar_protocol.dart';
import 'package:excar_protocol/target.dart';
import 'package:test/test.dart';

import 'helpers.dart';

Future<(ExcarController, SimulatedExcarLink)> simController(
    {ExcarControllerConfig config = fastConfig,
    SimFirmware firmware = SimFirmware.cm7,
    LineNoise noise = LineNoise.none}) async {
  final link = SimulatedExcarLink.fromSeed(await seedJson(),
      firmware: firmware, noise: noise);
  return (ExcarController(link, await tableStore(), config: config), link);
}

void main() {
  group('read-mode probe and latch (spec 4.2: C0, 01, 04 only)', () {
    test(
        'unknown target: READMEM probe, INVCMD confirmed by a resend, then '
        'READMEM_EX latched', () async {
      final (c, link) = await simController(config: probingConfig);
      final info = await c.connect();
      expect(info.readMode, ReadMode.readMemEx);
      final cmds = link.target.commandsSeen;
      expect(cmds.take(4), [
        cmdGetInfo,
        cmdReadMem, cmdReadMem, // INVCMD, confirmed
        cmdReadMemEx, // OK
      ]);
      // Latched: nothing but READMEM_EX afterwards.
      expect(cmds.skip(4).toSet(), {cmdReadMemEx});
      await c.readValues(['DCVoltage', 'IGBTTemperature']);
      await c.readMem(0x208, 2);
      expect(cmds.skip(4).toSet(), {cmdReadMemEx});
      expect(cmds.where((x) => x == cmdReadMem), hasLength(2));
      expect(link.target.forbiddenSeen, isEmpty);
      expect(info.identity.table, 'TFW-P0301');
    });

    test(
        'known CM7 firmware goes straight to READMEM_EX (no probe on the wire)',
        () async {
      final (c, link) = await simController();
      await c.connect();
      expect(link.target.commandsSeen.first, cmdGetInfo);
      expect(link.target.commandsSeen.skip(1).toSet(), {cmdReadMemEx});
      expect(c.stats.invCmd, 0);
    });

    test('permissive target keeps READMEM (16-bit addresses)', () async {
      final (c, link) = await simController(
          config: probingConfig, firmware: SimFirmware.permissive);
      await c.connect();
      expect(c.readMode, ReadMode.readMem);
      expect(link.target.commandsSeen[1], cmdReadMem);
      final v = await c.readMem(0x208, 2);
      expect(link.target.commandsSeen.last, cmdReadMem);
      expect(ByteData.sublistView(v).getUint16(0, Endian.little), 5041);
      expect(link.target.commandsSeen.toSet(), {cmdGetInfo, cmdReadMem});
    });

    test('a single (forged) INVCMD during the probe does not latch', () async {
      final sim = SimulatedExcarLink.fromSeed(await seedJson(),
          firmware: SimFirmware.permissive);
      final link = TamperLink(sim)
        ..matchNext = ((req) => req[1] == cmdReadMem)
        ..tamper = ((_) => encodeResponse(stsInvCmd));
      final c =
          ExcarController(link, await tableStore(), config: probingConfig);
      await c.connect();
      expect(c.readMode, ReadMode.readMem);
    });

    test(
        'read mode is frozen after connect: a later INVCMD is an error, not a fallback',
        () async {
      final (c, link) = await simController(
          config: probingConfig, firmware: SimFirmware.permissive);
      await c.connect();
      link.target.firmware = SimFirmware.cm7; // starts refusing READMEM
      await expectLater(
          c.readMem(0x208, 2), throwsA(isA<TargetStatusException>()));
      expect(c.readMode, ReadMode.readMem);
    });

    test('no driver path can encode READVAR or GETINFOBRIEF', () async {
      for (final mode in [SimFirmware.cm7, SimFirmware.permissive]) {
        final (c, link) =
            await simController(config: probingConfig, firmware: mode);
        await c.connect();
        await c.readFaults();
        await c.readValues(['DCVoltage']);
        expect(link.target.forbiddenSeen, isEmpty);
        expect(
            link.target.commandsSeen
                .toSet()
                .difference(kReadOnlyOpcodes.keys.toSet()),
            isEmpty);
      }
    });
  });

  group('chunking', () {
    test('chunks are cmdBuffSize-1 = 42 bytes; address advances by bytes',
        () async {
      final (c, link) = await simController();
      await c.connect();
      link.target.commandsSeen.clear();
      final data = await c.readMem(0x1300, 100);
      expect(data, link.target.ram.sublist(0x1300, 0x1364));
      expect(c.maxChunk, 42);
    });

    test('buffer-overflow status halves the chunk and retries', () async {
      final (c, link) = await simController(
          config: const ExcarControllerConfig(
              responseTimeout: Duration(milliseconds: 5),
              maxChunkOverride: 100));
      await c.connect();
      final before = c.stats.transactions;
      final data = await c.readMem(0x0200, 90);
      expect(data, link.target.ram.sublist(0x200, 0x200 + 90));
      // 100 -> RSPBUFFOVF -> 50 -> RSPBUFFOVF -> 25 OK x4 (90 = 25+25+25+15).
      expect(c.stats.transactions - before, 2 + 4);
    });
  });

  group('retries and noisy line', () {
    test(
        'noisy line (bit flips + dropped replies): identity, scales and values still exact',
        () async {
      final (c, link) = await simController(
          noise: const LineNoise(flipPerByte: 0.03, dropReply: 0.02, seed: 7));
      final info = await c.connect();
      expect(info.identity.toJson(), {
        'frame_id': 0,
        'config_id': 149,
        'sw_id': 4,
        'sw_ver': 201,
        'mot_id': 19,
        'mot_type': 2,
        'fw_id': 3,
        'fw_ver': 1,
        'enc_type': 1,
      });
      expect(info.scales['VoltageScale'], 100);
      for (var i = 0; i < 40; i++) {
        final v =
            await c.readValues(['DCVoltage', 'KSIVoltage', 'IGBTTemperature']);
        expect(v,
            {'DCVoltage': 50.41, 'KSIVoltage': 50.27, 'IGBTTemperature': 35});
      }
      expect(link.flippedBytes, greaterThan(10));
      expect(c.stats.checksumErrors + c.stats.timeouts, greaterThan(5));
      expect(c.stats.failedTransactions, 0);
      // ignore: avoid_print
      print(
          'noisy line: ${link.flippedBytes} flipped bytes, ${link.droppedReplies} '
          'dropped replies -> ${c.stats}');
    });

    test(
        'gives up after 15 attempts (bulk) / 3 (live) and asks for a reconnect',
        () async {
      final (c, link) = await simController();
      await c.connect();
      final tl = TamperLink(link)..mute = true;
      final c2 = ExcarController(tl, c.tables, config: fastConfig)
        ..info = c.info
        ..table = c.table;
      await expectLater(
          c2.readMem(0x208, 2), throwsA(isA<ExcarTransactionException>()));
      expect(c2.stats.attempts, 15);
      for (var i = 0; i < 3; i++) {
        await expectLater(c2.readMem(0x208, 2, lane: TxLane.live),
            throwsA(isA<ExcarTransactionException>()));
      }
      expect(c2.stats.attempts, 15 + 9);
      expect(c2.needsReconnect, isTrue);
    });

    test(
        'a reply that arrives after its attempt timed out is drained, '
        'never decoded as the next request', () async {
      final sim = SimulatedExcarLink.fromSeed(await seedJson());
      final link = _LatencyLink(sim, latency: const Duration(milliseconds: 20));
      final c = ExcarController(link, await tableStore(),
          config: const ExcarControllerConfig(
              responseTimeout: Duration(milliseconds: 40), liveAttempts: 1));
      await c.connect();
      final ram = sim.target.ram;
      // Two addresses whose 2-byte contents differ.
      const a = 0x208;
      var b = 0x300;
      while (ram[b] == ram[a] && ram[b + 1] == ram[a + 1]) {
        b += 2;
      }
      // A's reply comes 50 ms late: after A timed out (~42 ms) and after B
      // was written, but before B's own reply (20 ms after B).
      link.holdNext = const Duration(milliseconds: 50);
      await expectLater(c.readMem(a, 2, lane: TxLane.live),
          throwsA(isA<ExcarTransactionException>()));
      final got = await c.readMem(b, 2, lane: TxLane.live);
      expect(got, ram.sublist(b, b + 2));
      expect(c.stats.lateBytesDropped, greaterThan(0));
      expect(c.stats.toJson()['late_bytes_dropped'], c.stats.lateBytesDropped);
    });

    test('no GETINFO reply => "turn the key fully on"', () async {
      final (c, link) = await simController();
      final c2 = ExcarController(TamperLink(link)..mute = true, c.tables,
          config: const ExcarControllerConfig(
              responseTimeout: Duration(milliseconds: 1)));
      await expectLater(
          c2.getInfo(attempts: 2), throwsA(isA<ExcarNoTargetException>()));
    });

    test(
        'two compensating bit flips pass the checksum but not the verified read',
        () async {
      final (c, sim) = await simController();
      await c.connect();
      final link = TamperLink(sim)
        ..matchNext = ((req) => req[1] == cmdReadMemEx)
        ..tamper = ((r) {
          // +0x80 on two data bytes: sum unchanged, checksum still valid.
          final t = Uint8List.fromList(r);
          t[2] ^= 0x80;
          t[3] ^= 0x80;
          return t;
        });
      final c2 = ExcarController(link, c.tables, config: fastConfig)
        ..info = c.info;
      final v = await c2.readMemVerified(0x7A, 18);
      expect(v, sim.target.ram.sublist(0x7A, 0x7A + 18));
      expect(c2.stats.verifyMismatches, 1);
      expect(c2.stats.checksumErrors, 0);
    });
  });

  group('read-only by construction', () {
    test(
        'assertReadOnlyFrame rejects writes, multiple frames, junk and non-canonical frames',
        () {
      expect(
          assertReadOnlyFrame(buildReadMem(0x7A, 2, extended: true).frame).cmd,
          cmdReadMemEx);
      final bad = <String>[
        '2b 02 03 01 00 00 fa', // WRITEMEM
        '2b 05 06 01 00 00 00 00 00', // WRITEMEM_EX
        '2b e3 7a 00 00 00 a3', // WRITEVAR8
        '2b f0 7a 00 00 00 00 00 00 00 96', // WRITEVAR32
        '2b c0 40 2b c0 40', // two frames
        '2b c0 41', // bad checksum
        'c0 40', // no SOB
        '2b 04 05 02 7a 00 00 00 7b 00', // trailing byte
      ];
      for (final hex in bad) {
        expect(() => assertReadOnlyFrame(parseHex(hex)),
            throwsA(isA<ForbiddenFrameException>()),
            reason: hex);
      }
    });

    test('the simulated CM7 answers write frames with INVCMD and records them',
        () async {
      final link = SimulatedExcarLink.fromSeed(await seedJson());
      await link.write(parseHex('2b 02 03 01 00 00 fa'));
      final r = await link.read(timeout: const Duration(milliseconds: 10));
      expect(hexBytes(r), '2b 81 7f');
      expect(link.target.forbiddenSeen, [0x02]);
    });

    test('a full session sends only whitelisted opcodes', () async {
      final (c, link) = await simController(config: probingConfig);
      await c.connect();
      await c.readFaults();
      await c.readMany(c.table!.vars.values);
      expect(link.target.forbiddenSeen, isEmpty);
      expect(link.target.commandsSeen.every(isReadOnlyOpcode), isTrue);
    });

    test('TcpSerialLink refuses non-read frames before they reach the socket',
        () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final received = <int>[];
      server.listen((s) => s.listen(received.addAll));
      final link = await TcpSerialLink.connect('127.0.0.1', port: server.port);
      await expectLater(link.write(parseHex('2b 02 03 01 00 00 fa')),
          throwsA(isA<ForbiddenFrameException>()));
      await link.write(buildGetInfo().frame);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(hexBytes(received), '2b c0 40');
      await link.close();
      await server.close();
    });

    test('TcpSerialLink round trip against a local fake bridge', () async {
      final sim = SimulatedExcarLink.fromSeed(await seedJson());
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((s) => s.listen((d) => s.add(sim.target.handle(d))));
      final link = await TcpSerialLink.connect('127.0.0.1', port: server.port);
      final c = ExcarController(link, await tableStore(),
          config: const ExcarControllerConfig(
              responseTimeout: Duration(milliseconds: 200)));
      final info = await c.connect();
      expect(info.identity.table, 'TFW-P0301');
      expect((await c.readValues(['DCVoltage']))['DCVoltage'], 50.41);
      await c.close();
      await server.close();
    });
  });

  group('faults from the seeded target', () {
    test('history decodes with unverified analog fields; no active faults',
        () async {
      final (c, _) = await simController();
      await c.connect();
      final f = await c.readFaults();
      expect(f.faults.active, isEmpty);
      expect(f.alarms.active, isEmpty);
      final names =
          f.faults.history.chronological.map((r) => f.faults.defFor(r)!.name);
      expect(names, everyElement('UnderVoltage'));
      expect(
          f.alarms.history.chronological.map((r) => f.alarms.defFor(r)?.name),
          containsAll(['GearFault', 'HPD/SRO Fault']));
      expect(UnverifiedAnalog.confidence, FieldConfidence.unverified);
    });

    test('active mask bits resolve through the table (and fallback / unknown)',
        () async {
      final ft = await (await tableStore()).faultTable('TFW-P0301');
      final act = decodeActive(1 << 19, 1 << (63 - 32), ft, alarms: false);
      expect(act.map((a) => a.bit), [19, 63]);
      expect(act.first.name, 'UnderVoltage');
      expect(act.last.name, 'unknown_bit_63');
      final fb = ft.fallback.first;
      final bit = fb.faultIndex ?? fb.alarmIndex!;
      final viaFallback = decodeActive(
          bit < 32 ? 1 << bit : 0, bit >= 32 ? 1 << (bit - 32) : 0, ft,
          alarms: fb.faultIndex == null);
      expect(viaFallback.single.name, endsWith('(per fallback table)'));
    });

    test('BCD code normalisation for SW ID 1/2', () {
      expect(normalizeCode(0x17, 1), 17);
      expect(normalizeCode(0x17, 4), 0x17);
    });
  });

  test('planBlocks matches Python plan_blocks for the scale + pointer reads',
      () async {
    final t = await (await tableStore()).varTable('TFW-P0301');
    final vars = [...t.bySpecial('SCALE'), for (final n in kPointerVars) t[n]];
    final blocks = planBlocks(vars, 42);
    expect([for (final b in blocks) (b.start, b.size)],
        [(0x02, 28), (0xC0, 12), (0x988, 2), (0xB10, 16), (0xB38, 8)]);
  });
}

/// Delivers every reply after [latency]; [holdNext] delays the next one
/// further (a reply that arrives after its attempt timed out).
class _LatencyLink implements SerialLink {
  _LatencyLink(this.sim, {required this.latency});
  final SimulatedExcarLink sim;
  final Duration latency;
  Duration? holdNext;
  final _rx = RxBuffer();

  @override
  Future<void> write(Uint8List data) async {
    final reply = sim.target.handle(data);
    final d = holdNext ?? latency;
    holdNext = null;
    Timer(d, () => _rx.add(reply));
  }

  @override
  Future<Uint8List> read({required Duration timeout, int maxBytes = 512}) =>
      _rx.read(timeout, maxBytes);

  @override
  Future<void> flush() async => _rx.clear();

  @override
  Future<void> close() async {}
}
