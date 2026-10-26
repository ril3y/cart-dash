# cart_core

The only Cart Dash package that imports drivers: charger-kit's
`lester_protocol` (path `../../../charger-kit/packages/lester_protocol`) and
`excar_driver` / `excar_protocol` / `excar_tables`. Everything else reads the
`VehicleBus`. `test/import_boundary_test.dart` fails if any other package in
this repo imports, exports or `part`s `lester_*`, `excar_*` or
`serial_link*` (by `package:` URI or by a relative path into those package
directories or charger-kit) or depends on them. `test/no_command_surface_test.dart`
walks the public API of `cart_core.dart` and `io.dart` with the analyzer and
fails if any public member hands out a driver type (no `excar` getter, no
link or controller, `BridgeConnector` is opaque, `CartAssets` keeps its table
store and captures private).

## Sources (per bus)

`SourceConfig.fromEnvironment` reads `CHARGER_SOURCE`, `EXCAR_SOURCE`
(`sim | replay | bridge | live`, `tcp` = `bridge`), `SIM_SCENARIO`
(`drive | charging`) and `EXCAR_BRIDGE` (`host:port`, default
`127.0.0.1:5331`).

| | sim | replay | bridge | live |
|---|---|---|---|---|
| EXCAR | `SimulatedExcarLink` from the owner's seed | `ReplayLink` over `.hex` captures | `TcpSerialLink` to `tools/excar_tcp_bridge.py` (`io.dart`) | M2 (throws) |
| Charger | `SimulatedCharger` (firmware string `1.1.6`) | M0: throws | M0: throws | an injected `ChargerTransport` (lester_ble from the app) |

Quality: sim -> `sim`, replay -> `replay`, bridge/live -> `live`; anything
the driver marks stale, or that ages out, -> `stale`.

## M0 simulator scenarios

- **drive**: the controller sim plays the 60 s scripted drive (0 -> 25 mph
  with the E-curve creep, a hill sagging to 43.1 V with the
  UnderVoltageCutback alarm, regen, parked). `ctrl.limit_reason` goes
  `Power limited` -> `Speed cap 25` -> (cruise: none) -> `Battery sag` ->
  ... The charger sim is idle and unplugged.
- **charging**: the controller is parked (dump values); `ChargingScript`
  plays bulk -> absorb -> equalize -> done with SOC 35 -> 100 % on the
  `SimulatedCharger`, so values reach the bus through the real
  `ChargerSession` path (status polls + heartbeats; equalize via the
  post-charge state bit).

`dart run tool/watch_bus.dart [drive|charging] [seconds]` prints the bus once
a second (simulators only).

## Charger safety

- `ChargerBusSource` reads, and writes only from `send` (Start /
  Stop, called by `ChargerCommandGate` alone). The session runs with
  `syncClockOnConnect: false`; `ClockSyncPolicy` (default once per day) is
  the decision function for when clock sync gets wired.
- Commands exist only as `ChargerCommand.start / stop` behind a
  `ConfirmedIntent`: `IntentIssuer.beginHold` stamps finger-down with the
  issuer's own clock and `release` mints the intent only if at least 1.5 s
  passed (the caller never reports a duration); single-use, valid 10 s,
  bound to one gate. Refused while `|drive.speed_mph| > 0` (either
  direction, last known value, even stale) or while the charger is
  released. **Sim mode logs the command and sends nothing.** Live mode
  also needs the app's notice accepted, a ready link and Charger Link's
  state rules (Start: idle, AC present, no fault but `short`, battery
  >= 12 V; Stop: charging), then sends through the session's
  `ChargerClient` (`startCharge` / `stopCharge`, behind the library's
  allowlist) and waits up to 30 s for `charger.charging` to flip on the
  bus, logging `sent`, then `confirmed` / `notConfirmed` (or `failed`).
  `test/no_command_surface_test.dart` checks that `lib/` calls no other
  charger write or profile read, and those two only from
  `ChargerBusSource.send`.
- "Release charger": `CartCore.releaseCharger()` drops the BLE link (values
  stay as stale last-known, `charger.link` = `released`);
  `reclaimCharger()` takes it back. Releasing before `start()` keeps the new
  core off the charger (a source switch after "Release charger").
- `stop()` is safe at any moment, including while the controller link is
  opening or connecting: it closes the link, the source's stop is sticky,
  and a stopped core never restarts.

## body.lights

`LightsInput` -> `body.lights`. M0 uses `SimLightsToggle`
(`CartCore.simLights`). The real source later is the head unit's ILL input,
reported as the `com.qf.action.headlight_state` broadcast through
`cart_platform` (verify in M1).

## Read-only views for the app

- `CartAssets.fromReader(read)`: tables + sim seed through one reader
  (Flutter: `rootBundle` under a prefix); `CartAssets.bundleFiles` lists
  what to bundle, `io.dart`'s `bundledAssetSources()` resolves it on disk.
- `faultCatalog()`: name / effect / remedy per code (`FaultInfo`).
- `readFaultHistory()`: fault + alarm history (bulk lane, read twice,
  READMEM only) as `FaultHistoryEntry` (code, slot, approximate runtime,
  state). The unverified analog snapshot is not exposed at all.
- `batteryHealth(watering:)`: `charger_health` over the charge history ->
  `BatteryHealthView` (grade A-D from the worst finding, watering and
  equalize lines, cycle series). Sim: demo history from a separate
  in-memory `SimulatedCharger` read with the normal history request; other
  modes throw until the read-only history sync exists (M2).

## Tests

`dart test`: 42 tests.
