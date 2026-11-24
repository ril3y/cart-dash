// The relay box's USB console stuck after a USB bus suspend (BM2 on
// TinyUSB; K706, 2026-11-22): the box stays enumerated, takes no data and
// says nothing until a bus reset. The transport resets the USB port before
// the next open, at most so often. When resets go unanswered it says the
// head unit's USB is stuck (K706, 2026-11-23: a head-unit restart alone
// brought a silent box back; the box never lost power).
import 'dart:async';
import 'dart:typed_data';

import 'package:bm2_client/bm2_client.dart';
import 'package:cart_core/cart_core.dart' show RelayDiag, RelayStatus;
import 'package:cart_mesh/cart_mesh.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import 'usb_hang_test.dart' show HangHost, HangPort;

final _cmd = Uint8List.fromList('peers\r'.codeUnits);

void main() {
  final diag = <String>[];
  setUp(() {
    diag.clear();
    RelayDiag.sink = diag.add;
  });
  tearDown(() => RelayDiag.sink = null);

  /// A transport over [host] on fake time.
  UsbNodeTransport transport(FakeAsync fa, HangHost host) => UsbNodeTransport(
      host: host, clock: () => fa.getClock(DateTime(2026, 11, 22)).now());

  void open(FakeAsync fa, UsbNodeTransport t) {
    unawaited(t.open().catchError((Object _) {}));
    fa.elapse(const Duration(seconds: 3));
  }

  void writeFails(FakeAsync fa, UsbNodeTransport t) {
    unawaited(t.write(_cmd).catchError((Object _) {}));
    fa.elapse(const Duration(seconds: 4));
  }

  test(
      'a box that stops taking data: the next open resets its USB port, '
      'then opens it afresh with the same line discipline', () {
    fakeAsync((fa) {
      final stuck = HangPort('stuck', hangWrite: true);
      final again = HangPort('again'), fresh = HangPort('fresh');
      final host = HangHost([stuck, again, fresh]);
      final t = transport(fa, host);
      open(fa, t);
      writeFails(fa, t);
      expect(t.pendingReset, 'Relay box stopped taking data on USB');
      open(fa, t);
      expect(again.calls, ['reset'], reason: 'reset, nothing else');
      expect(fresh.calls, ['baud 115200', 'rts false', 'dtr true']);
      expect(t.state, TransportLink.open);
      expect(t.usbResets, 1);
      expect(t.pendingReset, isNull);
      expect(diag.any((l) => l.contains('USB reset #1 done')), isTrue);
    });
  });

  test('a plain reopen (nothing wrong) never resets', () {
    fakeAsync((fa) {
      final host = HangHost([HangPort('a'), HangPort('b')]);
      final t = transport(fa, host);
      open(fa, t);
      unawaited(t.close());
      fa.flushMicrotasks();
      open(fa, t);
      expect(host.opened.expand((p) => p.calls), isNot(contains('reset')));
      expect(t.usbResets, 0);
    });
  });

  test('the session reports it unanswered: reset before the next open', () {
    fakeAsync((fa) {
      final host = HangHost([HangPort('a'), HangPort('b'), HangPort('c')]);
      final t = transport(fa, host);
      open(fa, t);
      t.resetBeforeNextOpen('no answer to "peers" in 20 s');
      unawaited(t.close());
      fa.flushMicrotasks();
      open(fa, t);
      expect(host.opened[1].calls, ['reset']);
      expect(t.usbResets, 1);
      expect(diag.last, isNot(contains('FAILED')));
    });
  });

  test(
      'resets at least 30 s apart; unanswered twice: head unit USB stuck, '
      'and a byte from the box clears that', () {
    fakeAsync((fa) {
      final host = HangHost([
        for (var i = 0; i < 12; i++) HangPort('p$i', hangWrite: true),
      ]);
      final t = transport(fa, host);
      open(fa, t);
      writeFails(fa, t);
      open(fa, t); // reset #1, then open
      expect(t.usbResets, 1);
      writeFails(fa, t);
      open(fa, t); // within 30 s: no reset, still pending
      expect(t.usbResets, 1);
      expect(t.pendingReset, isNotNull);
      writeFails(fa, t);
      fa.elapse(const Duration(seconds: 30));
      open(fa, t); // reset #2
      expect(t.usbResets, 2);
      writeFails(fa, t);
      expect(t.lastOpenError, startsWith(RelayStatus.headUnitUsbStuck));
      expect(t.lastOpenError, contains('Restart the head unit'));
      // Now only every 5 minutes.
      fa.elapse(const Duration(minutes: 1));
      open(fa, t);
      expect(t.usbResets, 2);
      writeFails(fa, t);
      fa.elapse(const Duration(minutes: 5));
      open(fa, t);
      expect(t.usbResets, 3);
      // The box speaks: it is answering again.
      host.opened.last.input_.add(Uint8List.fromList('> '.codeUnits));
      fa.flushMicrotasks();
      expect(diag.last, contains('box answering again after 3 USB resets'));
      expect(t.lastOpenError, isNull);
    });
  });

  test(
      'a box that opens fine but never answers (the head unit\'s USB stuck): '
      'after two unanswered resets every open says so, until a byte comes', () {
    fakeAsync((fa) {
      final host = HangHost([for (var i = 0; i < 8; i++) HangPort('p$i')]);
      final t = transport(fa, host);
      // What the session does when no prompt comes 20 s after opening.
      void silent() {
        t.resetBeforeNextOpen('no prompt 20 s after opening');
        unawaited(t.close());
        fa.flushMicrotasks();
      }

      open(fa, t);
      silent();
      open(fa, t); // reset #1
      expect(t.state, TransportLink.open);
      expect(t.lastOpenError, isNull, reason: 'one reset may still fix it');
      fa.elapse(const Duration(seconds: 30));
      silent();
      open(fa, t); // reset #2: still nothing back
      expect(t.usbResets, 2);
      expect(t.state, TransportLink.open);
      expect(t.lastOpenError, startsWith(RelayStatus.headUnitUsbStuck));
      expect(t.lastOpenError, contains('2 USB resets'));
      silent();
      open(fa, t); // within 5 min: plain reopen, the message stays
      expect(t.usbResets, 2);
      expect(t.lastOpenError, startsWith(RelayStatus.headUnitUsbStuck));
      host.opened.last.input_.add(Uint8List.fromList('> '.codeUnits));
      fa.flushMicrotasks();
      expect(t.lastOpenError, isNull);
    });
  });
}
