// Parity fixture from BattleMesh 2.0 (BM2): battlemesh2/app/test/session/protocol_fakes.dart
// at commit c63d0f1. Kept as close to the original as the port allows, so
// drift from BM2 shows up as a failing test here.
/// Working test doubles for the S3 protocol seams (framer/classifier) plus a
/// write-recording transport decorator.
///
/// The S4 session layer is built and tested against the plan §5.1/§5.2
/// CONTRACTS; these fakes implement those contracts faithfully enough for
/// FSM tests scripted over MockTransport byte chunks. When S3 lands, the
/// session's default (real) framer/classifier take over in production wiring;
/// these remain the session suite's hermetic doubles.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:bm2_client/protocol/boot_detector.dart';
import 'package:bm2_client/protocol/line_classifier.dart';
import 'package:bm2_client/protocol/line_framer.dart';
import 'package:bm2_client/protocol/models.dart';
import 'package:bm2_client/transport/node_transport.dart';

/// Plan §5.1 contract: split on `\n`, strip trailing `\r`, accept bare `\r`;
/// prompt fires only when the held tail is exactly `"> "`; overlong tail
/// flushes.
class FakeLineFramer extends LineFramer {
  final List<int> _tail = [];
  bool _lastWasCr = false;

  @override
  List<FramerEvent> push(Uint8List chunk) {
    final out = <FramerEvent>[];
    for (final byte in chunk) {
      if (byte == 0x0A) {
        if (_lastWasCr) {
          _lastWasCr = false;
          continue; // the \n of a \r\n pair — line already emitted
        }
        out.add(LineOut(utf8.decode(_tail, allowMalformed: true)));
        _tail.clear();
      } else if (byte == 0x0D) {
        out.add(LineOut(utf8.decode(_tail, allowMalformed: true)));
        _tail.clear();
        _lastWasCr = true;
      } else {
        _lastWasCr = false;
        _tail.add(byte);
        if (_tail.length > LineFramer.maxTailBytes) {
          out.add(OverlongLine(utf8.decode(_tail, allowMalformed: true)));
          _tail.clear();
        }
      }
    }
    if (_tail.length == 2 && _tail[0] == 0x3E && _tail[1] == 0x20) {
      out.add(const PromptSeen());
      _tail.clear();
    }
    return out;
  }

  @override
  void reset() {
    _tail.clear();
    _lastWasCr = false;
  }
}

/// Plan §5.2 rule 4 banner set: `=====`, `BattleMesh 2.0`, `[OK] … started`.
class FakeBootDetector extends BootDetector {
  @override
  bool isBannerLine(String line) {
    final t = line.trim();
    return t.startsWith('=====') ||
        t == 'BattleMesh 2.0' ||
        (t.startsWith('[OK]') && t.endsWith('started'));
  }
}

/// Plan §5.2 ordered rule table.
class FakeLineClassifier extends LineClassifier {
  FakeLineClassifier() : super(bootDetector: FakeBootDetector());

  static final _dm = RegExp(r'^\[DM\] From ([0-9A-F]{16}): (.*)$');
  static final _bc = RegExp(r'^\[BC\] From ([0-9A-F]{16}): (.*)$');
  static final _evt = RegExp(r'^\[EVT\] ([A-Z0-9_]+)\.([A-Z0-9_]+)\s*(.*)$');
  static final _pending = RegExp(
    r'^\[(?:INF|WRN)\]\[DM\] Pending DM (sent|re-queued|dropped)',
  );
  static final _diag = RegExp(r'^\[(INF|WRN|ERR|DBG|RX|TX|AUTH|MERGE|Power)\]');

  @override
  ClassifiedLine classify(String line) {
    final dm = _dm.firstMatch(line);
    if (dm != null) {
      return InboundDm(
        line,
        InboundMsg(
          kind: InboundKind.dm,
          src: NodeId.parse(dm.group(1)!),
          body: dm.group(2)!,
          receivedAt: DateTime.now(),
        ),
      );
    }
    final bc = _bc.firstMatch(line);
    if (bc != null) {
      return InboundBc(
        line,
        InboundMsg(
          kind: InboundKind.broadcast,
          src: NodeId.parse(bc.group(1)!),
          body: bc.group(2)!,
          receivedAt: DateTime.now(),
        ),
      );
    }
    final evt = _evt.firstMatch(line);
    if (evt != null) {
      final kv = <String, String>{};
      for (final pair in evt.group(3)!.split(RegExp(r'\s+'))) {
        final eq = pair.indexOf('=');
        if (eq > 0) kv[pair.substring(0, eq)] = pair.substring(eq + 1);
      }
      return EvtLine(line, evt.group(1)!, evt.group(2)!, kv);
    }
    if (bootDetector.isBannerLine(line)) return BootBanner(line);
    final pending = _pending.firstMatch(line);
    if (pending != null) {
      final action = switch (pending.group(1)!) {
        'sent' => PendingDmAction.sent,
        're-queued' => PendingDmAction.requeued,
        _ => PendingDmAction.dropped,
      };
      return PendingDmLine(line, action);
    }
    if (_diag.hasMatch(line)) {
      return DiagLine(line, _diag.firstMatch(line)!.group(1)!);
    }
    return ResponseLine(line);
  }
}

/// Decorator recording every write (as UTF-8 text) so FSM tests can assert
/// the exact command sequence, probes included.
class RecordingTransport implements NodeTransport {
  final NodeTransport inner;
  final List<String> writes = [];
  int openCalls = 0;

  RecordingTransport(this.inner);

  /// Writes with the `\r` terminator stripped — command-shaped view.
  /// A bare probe `\r` shows up as ''.
  List<String> get commands => [
    for (final w in writes) w.replaceAll('\r', '').replaceAll('\n', ''),
  ];

  @override
  Stream<Uint8List> get bytes => inner.bytes;

  @override
  Stream<TransportLink> get link => inner.link;

  @override
  TransportCaps get caps => inner.caps;

  @override
  Future<void> open() {
    openCalls++;
    return inner.open();
  }

  @override
  Future<void> write(Uint8List data) {
    writes.add(utf8.decode(data, allowMalformed: true));
    return inner.write(data);
  }

  @override
  Future<void> close() => inner.close();
}
