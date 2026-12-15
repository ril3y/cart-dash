# Packages and apps

The repo has no root pubspec: each folder under `packages/` and `apps/` is
its own Dart or Flutter package, and `tools/check.sh` formats, analyzes and
tests each one.

**The driver rule.** Driver packages talk to hardware protocols (the EXCAR
controller, the Lester charger, the relay box console). Only `cart_core` and
its two Flutter halves may import them. The app and the other packages never
touch a driver: they read live cart values from the vehicle bus and reach
the rest (charger commands, device charge history, the relay box's
messages) through `cart_core`'s own classes. Data that is not about the
cart, such as weather and stored history, comes from the app's own services
and stores. `packages/cart_core/test/import_boundary_test.dart` enforces the
rule over every Dart file and pubspec in the repo, and the "Driver imports"
column below is read from that test.

"Local dependencies" are `path:` dependencies: other packages in this repo,
or in the sibling `charger-kit` checkout.

The table below is generated from the pubspecs: run
`dart run tool/gen_docs.dart` in `packages/repo_docs` after adding a
package or changing a description.

<!-- generated: packages -->

17 packages and apps. "Purpose" is the first sentence of each pubspec's `description`.

| Package | Folder | Purpose | Local dependencies | Driver imports |
|---|---|---|---|---|
| `cart_dash` | `apps/cart_dash` | Cart Dash: launcher/dash for the golf cart's Android head unit (1280x720, ratio 1.0), developed on macOS. | `cart_ble`, `cart_core`, `cart_log`, `cart_mesh`, `cart_setup`, `cart_usb`, `cart_ui`, `location_source`, `media_source`, `sky`, `vehicle_bus` | not allowed |
| `bm2_client` | `packages/bm2_client` | BattleMesh 2.0 console client, ported from the BM2 phone app (battlemesh2/app/lib/{transport,protocol,session} at c63d0f1): the byte transport seam, line framer and classifier, parsers, the one-in-flight command runner and the node session FSM, plus Cart Dash's ProvisionProfile and a scripted FakeNode for tests and `relay=sim`. | none | driver package |
| `cart_ble` | `packages/cart_ble` | Cart Dash's Bluetooth side of the Lester charger: adapter state, a scan for nearby chargers and the cart_core ChargerConnector for charger `live`. | `cart_core`, `lester_ble` (charger-kit), `lester_protocol` (charger-kit) | allowed |
| `cart_core` | `packages/cart_core` | Cart Dash core: the only package that drives charger and controller sessions (charger-kit's lester_protocol and the excar_* packages; cart_ble only supplies the BLE transport). | `bm2_client`, `cart_setup`, `excar_driver`, `excar_protocol`, `excar_tables`, `charger_health` (charger-kit), `lester_protocol` (charger-kit), `location_source`, `vehicle_bus` | allowed |
| `cart_log` | `packages/cart_log` | Cart Dash sessions and telemetry: a recorder that samples the vehicle bus (read-only) while a session is open, session detectors (charges and trips), analyzers that sum a session up, and the store they share. | `vehicle_bus` | not allowed |
| `cart_mesh` | `packages/cart_mesh` | Cart Dash's Flutter side of the relay box: the USB transport to the BM2 console (cart_usb, fixed DTR-high/RTS-low line discipline, always draining) and the opaque MeshConnector it hands to cart_core for relay `live`. | `bm2_client`, `cart_core`, `cart_usb` | allowed |
| `cart_setup` | `packages/cart_setup` | Cart Dash cart setup: which pack, controller, charger, battery monitor and relay box a cart has, as one validated, versioned description. | none | not allowed |
| `cart_ui` | `packages/cart_ui` | Cart Dash design system: palette (light first, matching dark), Montserrat with tabular figures, and the dash widgets (stage arch and ground grid, gear circle, soft tiles, volume slider, phase track, hold-to-confirm, sparkline, pack slab, recolourable cart art). | none | not allowed |
| `cart_usb` | `packages/cart_usb` | Cart Dash's USB serial ports on the head unit: the Dart side of the app's own `cartdash/usb` channel (UsbChannel.kt), which replaced the usb_serial plugin and felHR85 UsbSerial (whose USB transfers had no timeout and hung the app with the relay box). | none | not allowed |
| `excar_driver` | `packages/excar_driver` | EXCAR / Bintelli controller driver that reads, plus one reviewed tuning write (RAM only, to the parameters in excar_protocol's kTuningTargets) that the app builds in only with CARTDASH_CONTROLLER_WRITES: serial link abstraction, FreeMASTER controller with fallbacks/latches/retries/chunking, telemetry lanes with plausibility gates, fault decoding, and simulated / replay / TCP links. | `excar_protocol`, `excar_tables` | driver package |
| `excar_protocol` | `packages/excar_protocol` | FreeMASTER (legacy serial v3) framing for EXCAR/Bintelli motor controllers: 0x2B framing and stuffing, checksum, the read-opcode whitelist, request builders and a reply state machine, plus the encoder and frame check for the one tuning write (WRITEMEM_EX to the parameters in kTuningTargets only). | none | driver package |
| `excar_tables` | `packages/excar_tables` | Slim EXCAR controller variable and fault tables (TFW-P0300..P0304) generated from the vendor tables, plus a safe scale-formula evaluator (no eval). | none | driver package |
| `location_source` | `packages/location_source` | Where Cart Dash's GPS position comes from: a LocationSource interface (lat, lon, heading, speed, accuracy, fix/no fix) and SimLocationSource, a closed demo loop for the Mac. | none | not allowed |
| `media_source` | `packages/media_source` | What Cart Dash's Media app plays and controls: a MediaSource interface (now playing, transport, phones, volume) and SimMediaSource for the Mac. | none | not allowed |
| `repo_docs` | `packages/repo_docs` | Keeps docs/reference honest: generates the bus key and scope tables from the vehicle_bus registry and the package table from the pubspecs and import_boundary_test, and checks the dart-define list and the repo paths the docs name. | `cart_log`, `vehicle_bus` | not allowed |
| `sky` | `packages/sky` | The sun and the moon from a position and a time, offline: the NOAA solar position algorithm (elevation, azimuth, sunrise, sunset, civil dawn and dusk, golden hour) and the moon's phase and illumination (Meeus). | none | not allowed |
| `vehicle_bus` | `packages/vehicle_bus` | Cart Dash vehicle bus: the Signal model, the key registry (drive.*, pack.*, charger.*, ctrl.*, body.*, fault.*), permission scopes, per-subscriber throttling, and pure limit-reason helpers. | none | not allowed |

Driver packages are the names matching `^(lester_\w*|excar_\w*|serial_link\w*|bm2_\w*)$`. Besides them, only `cart_ble`, `cart_core`, `cart_mesh` may import or depend on one.
<!-- /generated -->
