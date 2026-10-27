# bm2_client

The BattleMesh 2.0 (BM2) console client Cart Dash uses to talk to the relay
box (docs/specs/relay-box-and-mesh-integration.md §4.1). Pure Dart.

A **driver package**: only `cart_core` and `cart_mesh` may import it
(`packages/cart_core/test/import_boundary_test.dart`). Apps never see it.

## Where it comes from

Ported, read-only, from the BM2 phone app at
`/Volumes/External/projects/battlemesh2/app/lib`, **commit `c63d0f1`**
("refactor(ui,app): drop the store-and-forward consumers of `dm queue`").
The directory layout under `lib/` mirrors BM2's (`transport/`, `protocol/`,
`session/`) so the two can be diffed file by file. Every ported file starts
with a header naming its source path and the commit.

| Ported | BM2 source |
|---|---|
| `NodeTransport`, `TransportCaps`, `PortGone`/`WriteFailed`/`OpenFailed` | `transport/node_transport.dart` |
| `MockTransport` (byte-scripted) | `transport/mock_transport.dart` |
| `LineFramer`, `LineClassifier`, `BootDetector` | `protocol/` |
| parsers, models, receipts, `text_ascii` | `protocol/` |
| `CommandRunner`, `NodeSession`, `Poller`, `DedupWindow`, `DmSendTracker`, `ReceiptTracker`, `SessionClock` | `session/` |

Not ported: BM2's `UsbSerialTransport` and `usb_attach_watcher` (plugins;
Cart Dash's USB transport lives in `cart_mesh`), `ble_transport`/`ble_scanner`
(flutter_blue_plus; Cart Dash's BLE transport will use `flutter_reactive_ble`),
`geo.dart`.

## What changed in the port

Kept as close to BM2 as possible. The deltas:

- `dart format` (tall style) and the repo's stricter lints: four
  `// ignore:` comments in `command_runner.dart`/`node_transport.dart` and
  one `on Object` added to a bare `catch` in `node_session.dart`. No logic
  change.
- `NodeSession` takes two optional arguments, both defaulting to BM2's
  behaviour:
  - `profile` (`ProvisionProfile`, new file `session/provision_profile.dart`):
    what PROVISIONING sends. Default `ProvisionProfile.bm2App` (BM2's own
    `json on`, `log debug`, `identity`, `status`, `peers`). Cart Dash uses
    `ProvisionProfile.cartDash`: `json on`, `log info`, `identity`, `status`,
    `ble` (prose), `control gpio list`. Seed results are kept in
    `NodeSession.provisioned`.
  - `openPreamble`: bytes written once after every successful open, before
    BOOT_WAIT's first `\r` probe. Cart Dash passes its line-kill (160 × BS,
    spec §5) so a command torn by a detach is erased instead of executed.

- `LineFramer` takes an optional `tailLimit` (default BM2's 1 KiB). Cart
  Dash uses 16 KiB: a full `inbox since 0` reply is one JSON line of up to
  32 records (about 10 KiB), which the 1 KiB guard tears into unparseable
  pieces. (Worth raising with BM2: its own app drains often enough not to
  meet it, but a phone away for a while would.)

## Cart Dash additions

- `ProvisionProfile` (above).
- `package:bm2_client/testing.dart`: `FakeNode`, a scripted relay box behind
  `NodeTransport` (spec §7): a line reader that keeps its partial line across
  a detach, the prompt, JSON mode, `control gpio list|read|write|toggle|pulse`
  for `RELAY_1..6` with the firmware's reply shapes, inbox, sends, auth, BLE
  posture, and fault knobs (restart, detach mid-write, torn renders, remote
  writes, BLE client lines, busy port). It backs `relay=sim` in the app and
  the cart_core tests.

## Parity tests

`test/parity/` holds BM2's own tests and `test/fixtures/transcripts/` its
real-node captures, copied from `battlemesh2/app/test` at **`c63d0f1`**, with
only the package name changed (`bm2_app` → `bm2_client`, `flutter_test` →
`test`) and the lint suppressions noted in each file header. A failure there
means the port drifted from BM2 (or BM2's contract did). Do not edit them to
make a change pass; re-port instead. BM2's fixtures README's
never-regenerate rule applies.

`test/fake_node_test.dart` covers the additions: provisioning with the Cart
Dash profile over USB-sized and BLE-sized chunks torn at random, the
line-kill preamble on both transports, and FakeNode's GPIO semantics.

## Updating the port

1. In battlemesh2, `git diff c63d0f1 <new> -- app/lib/{transport,protocol,session} app/test`.
2. Apply the same changes here (keep the Cart Dash deltas above).
3. Re-copy the parity tests and fixtures; bump the commit in every header
   and in this file.
4. If BM2 ever publishes these as packages (spec Appendix A), switch to
   path dependencies and delete this port.
