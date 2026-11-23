// A relay box that stops taking data on USB (K706, 2026-10-28: felHR85's
// unbounded bulk write hung the app). The transport bounds every port call,
// drops a hung port, and the session reconnects; nothing waits forever.
import 'dart:async';
import 'dart:typed_data';

import 'package:bm2_client/bm2_client.dart';
import 'package:cart_mesh/cart_mesh.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

/// A port whose calls can be made to never complete.
class HangPort implements UsbBoxPort {
  HangPort(this.name,
      {this.hangWrite = false, this.hangLines = false, this.hangClose = false});
  final String name;
  final bool hangWrite, hangLines, hangClose;
  final calls = <String>[];
  // ignore: close_sinks -- lives as long as the test.
  final input_ = StreamController<Uint8List>.broadcast();
  final written = <List<int>>[];
  bool closed = false;

  Future<void> _maybeHang(bool hang) =>
      hang ? Completer<void>().future : Future.value();

  @override
  Stream<Uint8List> get input => input_.stream;
  @override
  Future<void> setLineCoding(int baud) {
    calls.add('baud $baud');
    return _maybeHang(hangLines);
  }

  @override
  Future<void> setDtr(bool on) {
    calls.add('dtr $on');
    return _maybeHang(hangLines);
  }

  @override
  Future<void> setRts(bool on) {
    calls.add('rts $on');
    return _maybeHang(hangLines);
  }

  @override
  Future<void> write(Uint8List data) {
    written.add(data);
    return _maybeHang(hangWrite);
  }

  @override
  Future<void> close() {
    closed = true;
    calls.add('close');
    return _maybeHang(hangClose);
  }

  @override
  Future<bool> reset() async {
    closed = true;
    calls.add('reset');
    return true;
  }
}

class HangHost implements UsbBoxHost {
  HangHost(this.ports);
  final List<HangPort> ports;
  final opened = <HangPort>[];
  // ignore: close_sinks -- lives as long as the test.
  final attach = StreamController<(int, bool)>.broadcast();

  @override
  Future<List<UsbBoxDevice>> devices() async => [box];
  @override
  Stream<(int, bool)> get attachments => attach.stream;
  @override
  Future<UsbBoxPort?> open(UsbBoxDevice device) async {
    final p = ports.isEmpty ? HangPort('spare') : ports.removeAt(0);
    opened.add(p);
    return p;
  }

  /// Ports open at once (claimed and not closed).
  int get claimed => opened.where((p) => !p.closed).length;
}

const box = UsbBoxDevice(
    id: 7, vid: 0x303A, pid: 0x1001, product: 'Heltec WiFi LoRa 32 (V3)');

final _identity = Uint8List.fromList('identity\r'.codeUnits);

void main() {
  test('a write that never completes: times out, detaches, closes the port',
      () {
    fakeAsync((async) {
      final hung = HangPort('hung', hangWrite: true, hangClose: true);
      final host = HangHost([hung]);
      final t = UsbNodeTransport(host: host);
      final links = <TransportLink>[];
      final errors = <Object>[];
      t.link.listen(links.add);
      t.bytes.listen((_) {}, onError: errors.add);
      unawaited(t.open());
      async.flushMicrotasks();
      expect(t.state, TransportLink.open);

      Object? thrown;
      unawaited(t.write(_identity).catchError((Object e) => thrown = e));
      async.elapse(const Duration(seconds: 2));
      expect(thrown, isNull, reason: 'not yet: the bound is 3 s');
      async.elapse(const Duration(seconds: 2));
      expect(thrown, isA<PortGone>());
      expect(t.state, TransportLink.detached);
      expect(links.last, TransportLink.detached);
      expect(errors.single, isA<PortGone>());
      expect(t.lastOpenError, 'Relay box stopped taking data on USB');
      expect(hung.closed, isTrue, reason: 'the hung port is let go');
      // Its close never answers either: nothing waits on it.
      async.elapse(const Duration(seconds: 10));
      expect(async.pendingTimers, isEmpty);
      // Later writes fail at once.
      Object? again;
      unawaited(t.write(_identity).catchError((Object e) => again = e));
      async.flushMicrotasks();
      expect(again, isA<PortGone>());
    });
  });

  test('line setup that never answers: OpenFailed, port closed', () {
    fakeAsync((async) {
      final hung = HangPort('hung', hangLines: true);
      final host = HangHost([hung]);
      final t = UsbNodeTransport(host: host);
      Object? thrown;
      unawaited(t.open().catchError((Object e) => thrown = e));
      async.elapse(const Duration(seconds: 4));
      expect(thrown, isA<OpenFailed>());
      expect(t.lastOpenError, 'Relay box not answering on USB');
      expect(hung.closed, isTrue);
      expect(hung.calls, ['baud 115200', 'close'],
          reason: 'never past the line coding: DTR/RTS not touched');
    });
  });

  test('a close that never answers returns anyway', () {
    fakeAsync((async) {
      final host = HangHost([HangPort('a', hangClose: true)]);
      final t = UsbNodeTransport(host: host);
      unawaited(t.open());
      async.flushMicrotasks();
      var done = false;
      unawaited(t.close().then((_) => done = true));
      async.elapse(const Duration(seconds: 4));
      expect(done, isTrue);
    });
  });

  test('two opens at once claim the port once', () async {
    final host = HangHost([HangPort('a')]);
    final t = UsbNodeTransport(host: host);
    await Future.wait([t.open(), t.open()]);
    expect(host.opened.length, 1);
    expect(t.state, TransportLink.open);
  });

  test('the session reconnects after the hang: one claim, same discipline', () {
    fakeAsync((async) {
      final hung = HangPort('hung', hangWrite: true, hangClose: true);
      final reset = HangPort('reset'), fresh = HangPort('fresh');
      final host = HangHost([hung, reset, fresh]);
      final t = UsbNodeTransport(host: host);
      final s = NodeSession(transport: t, openPreamble: _identity);
      unawaited(s.connect());
      async.flushMicrotasks();
      expect(host.opened, [hung]);
      // The preamble write hangs; 3 s later the port is dropped and the
      // session waits out its backoff, then opens again: a box that
      // stopped taking data has its USB port reset first, then is opened
      // afresh.
      async.elapse(const Duration(seconds: 7));
      expect(host.opened, [hung, reset, fresh]);
      expect(reset.calls, ['reset']);
      expect(hung.closed, isTrue);
      expect(host.claimed, 1, reason: 'never two claims');
      expect(t.state, TransportLink.open);
      expect(fresh.calls, ['baud 115200', 'rts false', 'dtr true'],
          reason: 'dtrHighRtsLow again, never 1200 baud');
      expect(fresh.input_.hasListener, isTrue, reason: 'always drains');
      expect(s.currentPhase, isNot(SessionPhase.reconnectWait));
      unawaited(s.disconnect());
      async.elapse(const Duration(seconds: 4));
      async.flushMicrotasks();
    });
  });
}
