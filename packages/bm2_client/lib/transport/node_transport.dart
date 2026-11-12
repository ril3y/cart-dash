// Ported from BattleMesh 2.0 (BM2): battlemesh2/app/lib/transport/node_transport.dart
// at commit c63d0f1 (read-only port for Cart Dash; see
// packages/bm2_client/README.md for what changed and why).
/// Transport abstraction (plan §4).
///
/// LAYER 0 — bytes in/out, nothing else. Bytes, not lines: the prompt `"> "`
/// has no newline, so framing/prompt detection cannot live below the framer;
/// one LineFramer above the transport is tested once against every tearing
/// pathology, and a future BleTransport's read side is just bytes (MTU
/// chunking is its write-side private concern).
///
/// This file is deliberately pure Dart (no plugin imports) so `protocol/` and
/// `session/` code may depend on the interface without violating the §3
/// import hard rule.
library;

import 'dart:typed_data';

/// Physical link state only — no protocol phases (plan §4).
enum TransportLink {
  detached,
  attached,
  permissionPending,
  opening,
  open,
  error,
}

/// Static facts about a transport instance (plan §4).
class TransportCaps {
  /// True when opening the port resets the node — V3/CP2102: true (DTR pulse
  /// through the UART bridge); native ESP32-S3 CDC: false. The session's
  /// BOOT_WAIT uses this to decide whether to EXPECT a banner, but tolerates
  /// one either way (plan §5.3).
  final bool resetsOnOpen;

  /// Human-readable transport/device name for the Connect screen.
  final String name;

  /// Max bytes per single write() call. USB serial: 512 B (< the CLI's
  /// 576-byte line buffer, plan §4).
  final int maxWrite;

  const TransportCaps({
    required this.resetsOnOpen,
    required this.name,
    required this.maxWrite,
  });

  @override
  String toString() =>
      'TransportCaps($name resetsOnOpen=$resetsOnOpen maxWrite=$maxWrite)';
}

/// Typed transport failures (plan §4: "throws typed PortGone/WriteFailed,
/// never silent"). Sealed so callers can switch exhaustively.
sealed class TransportException implements Exception {
  final String message;
  const TransportException(this.message);

  @override
  // ignore: no_runtimetype_tostring -- verbatim from BM2 (debug text only).
  String toString() => '$runtimeType: $message';
}

/// The device disappeared: cable yank, OS revoked the port, or a write hit a
/// closed port. Detach is ALSO delivered as this error on [NodeTransport.bytes]
/// (plan §4). The session, not the transport, decides to wait for re-attach.
class PortGone extends TransportException {
  const PortGone([super.message = 'USB port gone']);
}

/// A write was attempted and failed while the port still exists.
class WriteFailed extends TransportException {
  const WriteFailed([super.message = 'write failed']);
}

/// open() could not bring the port up (permission denied, driver refused,
/// port parameters rejected). Distinct from [PortGone] so the session can
/// apply the 1 s/2 s/5 s open-failure backoff (plan §5.3 RECONNECT_WAIT).
class OpenFailed extends TransportException {
  const OpenFailed([super.message = 'open failed']);
}

/// The byte-level transport seam (plan §4). BLE and TCP:5051 are v2 files
/// implementing this same interface, not rewrites.
abstract interface class NodeTransport {
  /// Raw bytes as delivered by the OS — may be torn anywhere, incl. mid-UTF8.
  /// Emits a [PortGone] error on detach.
  Stream<Uint8List> get bytes;

  /// Physical link state only, no protocol phases.
  Stream<TransportLink> get link;

  /// V3/CP2102: resetsOnOpen=true; native CDC: false.
  TransportCaps get caps;

  /// Opens the port. DTR/RTS discipline is applied before this returns
  /// (plan §4). Throws [OpenFailed] on failure.
  Future<void> open();

  /// Writes [data], serialized internally, in chunks of at most
  /// [TransportCaps.maxWrite]. Throws typed [PortGone]/[WriteFailed],
  /// never silent.
  Future<void> write(Uint8List data);

  /// Closes the port. Idempotent.
  Future<void> close();
}
