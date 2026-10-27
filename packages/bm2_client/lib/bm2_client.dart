/// BattleMesh 2.0 console client for Cart Dash (pure Dart).
///
/// Ported from the BM2 phone app (`battlemesh2/app/lib`, commit c63d0f1):
/// the byte transport seam ([NodeTransport]), the [LineFramer] and
/// [LineClassifier], the parsers and models, the one-in-flight
/// [CommandRunner], the [NodeSession] FSM, [Poller] and the DM trackers.
/// Cart Dash adds [ProvisionProfile] and, in `package:bm2_client/testing.dart`,
/// the scripted `FakeNode`.
///
/// A driver package: only `cart_core` and `cart_mesh` may import it
/// (`packages/cart_core/test/import_boundary_test.dart`).
library;

export 'protocol/boot_detector.dart';
export 'protocol/line_classifier.dart';
export 'protocol/line_framer.dart';
export 'protocol/models.dart';
export 'protocol/parsers.dart';
export 'protocol/receipts.dart';
export 'protocol/text_ascii.dart';
export 'session/command_runner.dart';
export 'session/dedup_window.dart';
export 'session/dm_send_tracker.dart';
export 'session/node_session.dart';
export 'session/poller.dart';
export 'session/provision_profile.dart';
export 'session/receipt_tracker.dart';
export 'session/session_clock.dart';
export 'transport/node_transport.dart';
