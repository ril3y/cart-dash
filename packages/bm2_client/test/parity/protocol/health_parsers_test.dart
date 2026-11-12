// Parity fixture from BattleMesh 2.0 (BM2): battlemesh2/app/test/protocol/health_parsers_test.dart
// at commit c63d0f1. Kept as close to the original as the port allows, so
// drift from BM2 shows up as a failing test here.
// ignore_for_file: no_adjacent_strings_in_list -- verbatim BM2 test.
/// Node Health parsers (design spec §7 D57–D63) — pure Dart.
///
/// Wire shapes pinned by the firmware CLI sources (StatusCommand.h,
/// PowerCommand.h, RadioCommand.h, DmCommand.h, SignalsCommand.h): flat
/// `{…}` one-liners in json mode; every not-initialized path is
/// `{"error":"…"}` (D63 — rendered, never hidden).
library;

import 'package:bm2_client/protocol/parsers.dart';
import 'package:test/test.dart';

void main() {
  group('parseStatusDetails (D57)', () {
    test('parses the real status shape: state, score, behavior flags', () {
      final s = parseStatusDetails([
        '{"state":"SYNCHRONIZED","score":84,"txInfraBeacon":true,'
            '"txPeerBeacon":false,"relay":true,"sleepAggressive":false,'
            '"timeSynced":true}',
      ])!;
      expect(s.state, 'SYNCHRONIZED');
      expect(s.score, 84);
      expect(s.txInfraBeacon, isTrue);
      expect(s.txPeerBeacon, isFalse);
      expect(s.relay, isTrue);
      expect(s.sleepAggressive, isFalse);
      expect(s.timeSynced, isTrue);
      expect(s.error, isNull);
    });

    test('flags absent from the JSON stay null (chip simply absent)', () {
      final s = parseStatusDetails(['{"state":"ORPHAN","score":12}'])!;
      expect(s.txInfraBeacon, isNull);
      expect(s.timeSynced, isNull);
    });

    test('error shape carries the error string (D63), never hides', () {
      final s = parseStatusDetails([
        '{"error":"DynamicNode not initialized"}',
      ])!;
      expect(s.error, 'DynamicNode not initialized');
      expect(s.state, isNull);
    });

    test('prose / no JSON → null (drift, stale section kept)', () {
      expect(parseStatusDetails(['State: SYNCHRONIZED']), isNull);
      expect(parseStatusDetails(const []), isNull);
      expect(parseStatusDetails(['{"mode":"json"}']), isNull);
    });
  });

  group('parsePowerInfo (D59 + D57 breakdown)', () {
    const real =
        '{"usbConnected":false,"batteryMv":4012,'
        '"batteryPercent":82,"chargeTrend":"discharging","smoothedMv":4008,'
        '"powerState":"BATTERY_OK","powerScore":40,"mode":"active",'
        '"sleepInhibit":9,"canSleep":false,'
        '"authority":{"power":40,"time":85,"rf":72,"uptime":60,'
        '"composite":63,"isAuthority":false,'
        '"authorityId":"89e23971c06e3b42","authorityScore":90}}';

    test('parses the real power shape incl. nested authority', () {
      final p = parsePowerInfo([real])!;
      expect(p.usbConnected, isFalse);
      expect(p.batteryMv, 4012);
      expect(p.batteryPercent, 82);
      expect(p.chargeTrend, 'discharging');
      expect(p.smoothedMv, 4008);
      expect(p.powerState, 'BATTERY_OK');
      expect(p.powerScore, 40);
      expect(p.mode, 'active');
      expect(p.sleepInhibit, 9);
      expect(p.canSleep, isFalse);
      final a = p.authority!;
      expect(a.power, 40);
      expect(a.time, 85);
      expect(a.rf, 72);
      expect(a.uptime, 60);
      expect(a.composite, 63);
      expect(a.isAuthority, isFalse);
    });

    test('0 mV battery (no ADC — firmware prose says N/A) → null, not 0%', () {
      final p = parsePowerInfo([
        '{"usbConnected":true,"batteryMv":0,"batteryPercent":0,'
            '"chargeTrend":"unknown","smoothedMv":0,"powerState":"MAINS",'
            '"powerScore":100,"mode":"active","sleepInhibit":0,'
            '"canSleep":true}',
      ])!;
      expect(p.batteryMv, isNull);
      expect(p.batteryPercent, isNull);
      expect(p.smoothedMv, isNull);
      expect(p.powerState, 'MAINS');
      expect(p.authority, isNull); // no node → no breakdown, stays null
    });

    test('error shape → error field (D63)', () {
      final p = parsePowerInfo(['{"error":"Platform not initialized"}'])!;
      expect(p.error, 'Platform not initialized');
      expect(p.powerState, isNull);
    });

    test('non-power JSON / prose → null', () {
      expect(parsePowerInfo(['{"mode":"json"}']), isNull);
      expect(parsePowerInfo(['=== Hardware Power ===']), isNull);
    });
  });

  group('parseRadioStats (D60)', () {
    test('maps the wire keys onto the seven diagnostic counters', () {
      final r = parseRadioStats([
        '{"packetsReceived":142,"packetsDropped":1,"irqCount":151,'
            '"emptyFifoCount":0,"crcErrors":2,"radioErrors":0,'
            '"timeoutCount":3,"rxRestartCount":4,"rxRestartErrors":0,'
            '"maxQueueDepth":5,"isrCount":151}',
      ])!;
      expect(r.rx, 142);
      expect(r.dropped, 1);
      expect(r.crcErrors, 2);
      expect(r.radioErrors, 0);
      expect(r.timeouts, 3);
      expect(r.rxRestarts, 4);
      expect(r.queueHigh, 5);
      expect(r.error, isNull);
    });

    test('"Radio not initialized" error shape → error field (D63)', () {
      final r = parseRadioStats(['{"error":"Radio not initialized"}'])!;
      expect(r.error, 'Radio not initialized');
      expect(r.rx, isNull);
    });

    test('prose → null', () {
      expect(parseRadioStats(['Radio Configuration:']), isNull);
    });
  });

  group('parseDmStatus (D61)', () {
    test('dm status: sessions / capacity', () {
      final d = parseDmStatus(['{"sessions":3,"capacity":8}'])!;
      expect(d.sessions, 3);
      expect(d.capacity, 8);
    });

    test('dm status error shape', () {
      final d = parseDmStatus(['{"error":"DM not initialized"}'])!;
      expect(d.error, 'DM not initialized');
    });
  });

  group('parseSignals (D62)', () {
    test('parses the four surfaced counters from the real shape', () {
      final s = parseSignals([
        '{"published":412,"dispatched":410,"dropped":2,'
            '"listenerOverflow":0,"queueDepth":0,"queueHighWater":4,'
            '"queueSize":16,"listenerCount":3,"maxListeners":8,'
            '"listeners":[{"index":0,"mask":"0x00000000000000FF"}]}',
      ])!;
      expect(s.published, 412);
      expect(s.dispatched, 410);
      expect(s.dropped, 2);
      expect(s.queueHighWater, 4);
    });

    test('error shape → error field', () {
      final s = parseSignals(['{"error":"EventBus not initialized"}'])!;
      expect(s.error, 'EventBus not initialized');
    });

    test('unexpected shape → null (card falls back to raw lines, D62)', () {
      expect(parseSignals(['=== Signal Bus ===', 'Published:   412']), isNull);
      expect(parseSignals(['{"unrelated":true}']), isNull);
      expect(parseSignals(const []), isNull);
    });
  });
}
