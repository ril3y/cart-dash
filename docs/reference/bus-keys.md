# Bus keys

Live vehicle values (speed, pack, charger, controller, lights, GPS, relay
box, mesh summary) reach the dash as vehicle bus keys such as
`drive.speed_mph`. This page lists every key the bus accepts. Not
everything the dash shows is on the bus: cached weather, message bodies,
and stored charge and trip history come from their own services and stores.

- **Source of truth:** `Keys.specs` in `packages/vehicle_bus/lib/src/keys.dart`.
  Publishing a key that is not registered there, or a value of the wrong
  type, throws (`BusWriter.put` in `packages/vehicle_bus/lib/src/bus.dart`).
- **Who writes:** only `cart_core` holds the bus writer.
- **Who reads:** built-in apps read any key. Mini-apps read only the keys
  their manifest grants, and native bus subscribers only what their scopes
  grant (`docs/reference/scopes.md`, which covers both).
- **Quality:** each value carries `live`, `sim`, `replay` or `stale`.
  - "Stale after": a fresh value older than this is marked `stale` by
    `BusWriter.sweepStale`.
  - "No age limit": the value never goes stale by age. Its source can still
    mark it stale (`BusWriter.markStale`, or a write with quality `stale`),
    for example when a link drops.
- **Session logging** (`packages/cart_log`). A key is logged only while a
  session whose detector selects it is open:
  - "Logged in sessions" names those session types: the detectors the
    recorder runs (`ChargeDetector`, `TripDetector`), each with its list of
    keys (`signals`). This is sampled telemetry only. "none" means no
    session samples the key; a session can still keep a value of it as its
    own metadata (a charge stores its final SOC from
    `battery.charge_end_soc_pct` with the session:
    `packages/cart_log/lib/src/detector.dart`).
  - "Log sampling" is how often a logged key is sampled: the key's own
    `RecordHint`, or the recorder's default (`Recorder.defaultHint`) when
    it has none. On-change samples of one key are at least a second apart
    (`Recorder.minSpacing`).

The table below is generated. Do not edit it by hand: change the registry,
then run `dart run tool/gen_docs.dart` in `packages/repo_docs`.
`packages/repo_docs/test/reference_docs_test.dart` fails while it is stale.

## Which code fills each namespace

Hand-written. The test checks that every namespace has a row and that each
file named writes at least one key of that namespace (a key passed directly
to a bus write, or to the file's own write helper). It does not prove that
file fills every key in the namespace.

| Namespace | Filled by (in `packages/cart_core/lib/src/`) |
|---|---|
| `drive` | `excar_source.dart` (the EXCAR controller) |
| `pack` | `excar_source.dart` (the pack as the controller sees it) |
| `charger` | `charger_source.dart` (the Lester charger) |
| `ctrl` | `excar_source.dart`; `cart_core.dart` sets `ctrl.link` while it reconnects |
| `body` | `lights.dart` (`body.lights`) and `acc.dart` (`body.acc` on a key-following installation) |
| `fault` | `excar_source.dart` |
| `gps` | `gps.dart` (the head unit's receiver or the simulated loop) |
| `battery` | `pack_fusion.dart` and `battery_estimate.dart` (one fused pack view from whatever measures it) |
| `accessory` | `relay/accessory_service.dart` (the relay box's readback) |
| `relay` | `relay/relay_box.dart` |
| `mesh` | `relay/mesh_service.dart` (a summary only, never message bodies) |

## All keys

<!-- generated: bus-keys -->

106 keys in 11 namespaces.

### `drive.*`

| Key | Type | Unit | Stale after | Logged in sessions | Log sampling | Native scopes | Meaning |
|---|---|---|---|---|---|---|---|
| `drive.speed_mph` | number | mph | 1 s | trip | every 5 s or on a change of 0.5 | `vehicle.drive.read` | Vehicle speed |
| `drive.speed_kmh` | number | km/h | 1 s | none | default (every 5 s or on any change) | `vehicle.drive.read` | Vehicle speed (VehSpeedKmh) |
| `drive.speed_from_rpm_mph` | number | mph | 1 s | none | default (every 5 s or on any change) | `vehicle.drive.read` | Speed derived from motor rpm (cross-check only) |
| `drive.motor_rpm` | number | rpm | 1 s | none | default (every 5 s or on any change) | `vehicle.drive.read` | Motor speed |
| `drive.throttle_pct` | number | % | 1 s | none | default (every 5 s or on any change) | `vehicle.drive.read` | Throttle opening |
| `drive.gear` | text |  | 5 s | none | default (every 5 s or on any change) | `vehicle.drive.read` | F, N or R from the direction inputs |
| `drive.power_kw` | number | kW | 1 s | trip | every 5 s or on a change of 0.1 | `vehicle.drive.read` | Pack power; positive = draw, negative = regen |
| `drive.park_brake` | boolean |  | 5 s | none | default (every 5 s or on any change) | `vehicle.drive.read` | Parking brake set, per the active input map (ctrl.input_map). Absent where the map has no source for it; trust it only when ctrl.inputs_verified lists park_brake |
| `drive.brake_pedal` | boolean |  | 5 s | none | default (every 5 s or on any change) | `vehicle.drive.read` | Foot brake pressed, per the active input map. Absent where the cart does not sense the pedal; trust it only when ctrl.inputs_verified lists brake_pedal |

### `pack.*`

| Key | Type | Unit | Stale after | Logged in sessions | Log sampling | Native scopes | Meaning |
|---|---|---|---|---|---|---|---|
| `pack.voltage` | number | V | 1 s | none | every 5 s or on a change of 0.2 | `vehicle.pack.read` | Pack voltage (DCVoltage) |
| `pack.current` | number | A | 1 s | none | every 5 s or on a change of 0.5 | `vehicle.pack.read` | Pack current (DCCurrent) as the controller sees it: draw positive, regen negative (after the cart profile's invertPackCurrent) |
| `pack.soc_pct` | number | % | 5 s | none | every 1 min or on a change of 1 | `vehicle.pack.read` | SOC (BatBdiPercentage) |

### `charger.*`

| Key | Type | Unit | Stale after | Logged in sessions | Log sampling | Native scopes | Meaning |
|---|---|---|---|---|---|---|---|
| `charger.link` | text |  | no age limit | none | default (every 5 s or on any change) | `charger.status.read` | idle \| connecting \| ready \| reconnecting \| released |
| `charger.released` | boolean |  | no age limit | none | default (every 5 s or on any change) | `charger.status.read` | Head unit released the charger link for the phone |
| `charger.other_client` | boolean |  | no age limit | none | default (every 5 s or on any change) | `charger.status.read` | Another phone/tablet seems connected to the charger |
| `charger.charging` | boolean |  | 20 s | none | every 1 min or on any change | `charger.status.read` | A charge cycle is running |
| `charger.phase` | number |  | 20 s | none | every 1 min or on any change | `charger.status.read` | Raw charge phase (-1 = idle) |
| `charger.stage` | text |  | 20 s | none | every 1 min or on any change | `charger.status.read` | idle \| bulk \| absorb \| finish \| equalize \| balance \| phase N |
| `charger.soc_pct` | number | % | 20 s | none | every 1 min or on a change of 1 | `charger.status.read` | Charger SOC estimate |
| `charger.minutes_left` | number | min | 20 s | charge | every 1 min or on a change of 5 | `charger.status.read` | Charge time remaining |
| `charger.minutes_charging` | number | min | 20 s | none | default (every 5 s or on any change) | `charger.status.read` | Minutes since this charge started, by the charger's own count (dates a charge first seen mid-way) |
| `charger.amp_hours` | number | Ah | 20 s | none | every 1 min or on a change of 0.5 | `charger.status.read` | Ah into this charge |
| `charger.ac_volts` | number | V | 20 s | charge | every 1 min or on a change of 3 | `charger.status.read` | AC line voltage |
| `charger.ac_present` | boolean |  | 20 s | none | every 1 min or on any change | `charger.status.read` | AC present (heartbeat) |
| `charger.volts` | number | V | 20 s | none | every 5 s or on a change of 0.2 | `charger.status.read` | Output voltage (heartbeat) |
| `charger.amps` | number | A | 20 s | none | every 5 s or on a change of 0.5 | `charger.status.read` | Output current (heartbeat) |
| `charger.battery_temp_c` | number | °C | 20 s | none | every 1 min or on a change of 1 | `charger.status.read` | Battery probe temperature |
| `charger.led_fault` | text |  | 20 s | none | default (every 5 s or on any change) | `charger.status.read` | Fault inferred from the LEDs |
| `charger.profile_number` | number |  | 20 s | none | default (every 5 s or on any change) | `charger.status.read` | Active profile number |

### `ctrl.*`

| Key | Type | Unit | Stale after | Logged in sessions | Log sampling | Native scopes | Meaning |
|---|---|---|---|---|---|---|---|
| `ctrl.link` | text |  | no age limit | none | default (every 5 s or on any change) | `vehicle.ctrl.read` | none (no cable) \| connecting \| connected \| off (cable present, controller silent: key off) \| lost |
| `ctrl.motor_current` | number | A | 1 s | none | default (every 5 s or on any change) | `vehicle.ctrl.read` | Motor current |
| `ctrl.ksi_voltage` | number | V | 5 s | none | default (every 5 s or on any change) | `vehicle.ctrl.read` | Key switch input voltage |
| `ctrl.supply_voltage` | number | V | 5 s | none | default (every 5 s or on any change) | `vehicle.ctrl.read` | Controller 12 V supply |
| `ctrl.igbt_temp_c` | number | °C | 5 s | trip | every 1 min or on a change of 1 | `vehicle.thermal.read`, `vehicle.ctrl.read` | Controller (MCU) temperature |
| `ctrl.motor_temp_c` | number | °C | 5 s | trip | every 1 min or on a change of 1 | `vehicle.thermal.read`, `vehicle.ctrl.read` | Motor temperature |
| `ctrl.board_temp_c` | number | °C | 5 s | trip | every 1 min or on a change of 1 | `vehicle.thermal.read`, `vehicle.ctrl.read` | Control board temperature |
| `ctrl.odometer_km` | number | km | 5 s | trip | every 1 min or on a change of 0.05 | `vehicle.ctrl.read` | Odometer (TotalMeater) |
| `ctrl.operating_hours` | number | h | 5 s | none | default (every 5 s or on any change) | `vehicle.ctrl.read` | Controller operating time |
| `ctrl.active_fault_code` | number |  | 5 s | none | default (every 5 s or on any change) | `vehicle.faults.read`, `vehicle.ctrl.read` | ActiveFault (0 = none) |
| `ctrl.uv_derate_pct` | number | % | 1 s | none | default (every 5 s or on any change) | `vehicle.ctrl.read` | Under-voltage power allowance from the derate table |
| `ctrl.limit_reason` | text |  | 1 s | trip | default (every 5 s or on any change) | `vehicle.faults.read`, `vehicle.ctrl.read` | Active limit label, or null when nothing limits |
| `ctrl.input_map` | text |  | no age limit | none | default (every 5 s or on any change) | `vehicle.ctrl.read` | Id of the active controller input map (by identity or the owner's pick); null when none fits |
| `ctrl.inputs_verified` | list |  | no age limit | none | default (every 5 s or on any change) | `vehicle.ctrl.read` | Inputs of the active map checked on a real cart (e.g. [park_brake, gear_forward]); the rest are vendor logic |

### `body.*`

| Key | Type | Unit | Stale after | Logged in sessions | Log sampling | Native scopes | Meaning |
|---|---|---|---|---|---|---|---|
| `body.lights` | boolean |  | no age limit | none | default (every 5 s or on any change) | `vehicle.body.read` | Headlights on (head unit ILL input) |
| `body.acc` | boolean |  | no age limit | none | every 1 min or on any change | `vehicle.body.read` | Key on from the head unit ACC input when its wiring follows the cart key. The trip detector uses this when the controller gives no key state. |

### `fault.*`

| Key | Type | Unit | Stale after | Logged in sessions | Log sampling | Native scopes | Meaning |
|---|---|---|---|---|---|---|---|
| `fault.codes` | list |  | 5 s | none | default (every 5 s or on any change) | `vehicle.faults.read` | Active fault codes |
| `fault.names` | list |  | 5 s | none | default (every 5 s or on any change) | `vehicle.faults.read` | Active fault names |
| `fault.alarm_codes` | list |  | 5 s | none | default (every 5 s or on any change) | `vehicle.faults.read` | Active alarm codes |
| `fault.alarm_names` | list |  | 5 s | none | default (every 5 s or on any change) | `vehicle.faults.read` | Active alarm names |

### `gps.*`

| Key | Type | Unit | Stale after | Logged in sessions | Log sampling | Native scopes | Meaning |
|---|---|---|---|---|---|---|---|
| `gps.fix` | boolean |  | no age limit | none | default (every 5 s or on any change) | `location.read` | The receiver has a position fix. Published on each change, so its timestamp is when the fix came or went |
| `gps.lat` | number | ° | 5 s | trip | every 5 s or on a change of 0.00002 | `location.read` | Latitude (WGS84) |
| `gps.lon` | number | ° | 5 s | trip | every 5 s or on a change of 0.00002 | `location.read` | Longitude (WGS84) |
| `gps.heading_deg` | number | ° | 5 s | none | default (every 5 s or on any change) | `location.read` | Course over ground, clockwise from north; null when the receiver reports none (standing still) |
| `gps.speed_mph` | number | mph | 5 s | none | default (every 5 s or on any change) | `location.read` | Ground speed from GPS (cross-check; the dash shows drive.speed_mph) |
| `gps.accuracy_m` | number | m | 5 s | none | default (every 5 s or on any change) | `location.read` | Horizontal accuracy |

### `battery.*`

| Key | Type | Unit | Stale after | Logged in sessions | Log sampling | Native scopes | Meaning |
|---|---|---|---|---|---|---|---|
| `battery.voltage` | number | V | 20 s | charge, trip | every 2 s or on a change of 0.1 | `vehicle.pack.read` | Pack voltage, from the best device that measures it (source names it) |
| `battery.current` | number | A | 20 s | charge, trip | every 2 s or on a change of 0.5 | `vehicle.pack.read` | Pack current: positive = into the pack (charge, regen), negative = out (draw). The one sign convention |
| `battery.state` | text |  | 20 s | charge | every 1 min or on any change | `vehicle.pack.read` | charging \| discharging \| resting, from the current (with hysteresis); a device that says it charges only when nothing measures the current |
| `battery.plugged` | boolean |  | 20 s | charge | every 1 min or on any change | `vehicle.pack.read` | A charger is connected (a device that can tell) |
| `battery.stage` | text |  | 20 s | charge | every 1 min or on any change | `vehicle.pack.read` | The charging device's own name for its stage (display and diagnostics only; decisions use battery.charge_phase and battery.charge_outcome) |
| `battery.charge_phase` | text |  | 20 s | charge | every 1 min or on any change | `vehicle.pack.read` | Charge phase, from a device that reports one: idle \| charging (main charge) \| topping (absorption, finishing) \| maintaining (after a completed charge: float, equalize, balance). Absent: no device reports phases |
| `battery.charge_outcome` | text |  | no age limit | charge | every 1 min or on any change | `vehicle.pack.read` | How the last charge on this plug-in ended, by the device that ran it: complete \| interrupted \| fault \| unknown. The timestamp is when it ended. A completed charge is not by itself a full pack (battery.soc_anchor says that) |
| `battery.charge_end_soc_pct` | number | % | no age limit | none | every 1 min or on any change | `vehicle.pack.read` | The SOC estimate as it stood once it took a charge outcome (a charge's final SOC, whatever the device). The timestamp is the outcome's |
| `battery.charge_ah` | number | Ah | 20 s | charge | every 1 min or on a change of 0.5 | `vehicle.pack.read` | Ah into the pack this charge: a device's counter, else counted from battery.current while charging |
| `battery.charge_minutes` | number | min | 20 s | none | default (every 5 s or on any change) | `vehicle.pack.read` | Minutes this charge has run by a device's own count (dates a charge first seen mid-way) |
| `battery.temp_c` | number | °C | 20 s | charge | every 1 min or on a change of 1 | `vehicle.pack.read` | Warmest pack temperature a device reports |
| `battery.device_soc_pct` | number | % | 20 s | none | default (every 5 s or on any change) | `vehicle.pack.read` | The best SOC a device reports (input to the dash's own battery.soc_pct) |
| `battery.device_soc_kind` | text |  | 20 s | none | default (every 5 s or on any change) | `vehicle.pack.read` | measured \| estimated: how far to trust battery.device_soc_pct |
| `battery.device_soc_role` | text |  | 20 s | none | default (every 5 s or on any change) | `vehicle.pack.read` | bms \| shunt \| charger \| controller: the kind of device behind battery.device_soc_pct |
| `battery.soc_pct` | number | % | 30 s | charge, trip | every 1 min or on a change of 1 | `vehicle.pack.read` | The dash's state of charge (0 % = the usable floor) |
| `battery.soc_source` | text |  | 30 s | none | every 1 min or on any change | `vehicle.pack.read` | bms \| shunt \| estimate |
| `battery.soc_anchor` | text |  | 30 s | none | every 1 min or on any change | `vehicle.pack.read` | Estimate pinned to: full \| rest_voltage \| controller \| charger \| measured |
| `battery.ah_since_full` | number | Ah | 30 s | none | every 1 min or on a change of 0.5 | `vehicle.pack.read` | Net Ah out since the last full charge (estimate) |

### `accessory.*`

| Key | Type | Unit | Stale after | Logged in sessions | Log sampling | Native scopes | Meaning |
|---|---|---|---|---|---|---|---|
| `accessory.light.low_beam` | boolean |  | 15 s | none | default (every 5 s or on any change) | `vehicle.accessory.read` | On as the relay box reads its pin back (GPIO level, not proof the load has power) |
| `accessory.light.low_beam_src` | text |  | 15 s | none | default (every 5 s or on any change) | `vehicle.accessory.read` | self \| remote \| unknown: who changed it last |
| `accessory.light.high_beam` | boolean |  | 15 s | none | default (every 5 s or on any change) | `vehicle.accessory.read` | On as the relay box reads its pin back (GPIO level, not proof the load has power) |
| `accessory.light.high_beam_src` | text |  | 15 s | none | default (every 5 s or on any change) | `vehicle.accessory.read` | self \| remote \| unknown: who changed it last |
| `accessory.light.running` | boolean |  | 15 s | none | default (every 5 s or on any change) | `vehicle.accessory.read` | On as the relay box reads its pin back (GPIO level, not proof the load has power) |
| `accessory.light.running_src` | text |  | 15 s | none | default (every 5 s or on any change) | `vehicle.accessory.read` | self \| remote \| unknown: who changed it last |
| `accessory.light.rope` | boolean |  | 15 s | none | default (every 5 s or on any change) | `vehicle.accessory.read` | On as the relay box reads its pin back (GPIO level, not proof the load has power) |
| `accessory.light.rope_src` | text |  | 15 s | none | default (every 5 s or on any change) | `vehicle.accessory.read` | self \| remote \| unknown: who changed it last |
| `accessory.light.overhead` | boolean |  | 15 s | none | default (every 5 s or on any change) | `vehicle.accessory.read` | On as the relay box reads its pin back (GPIO level, not proof the load has power) |
| `accessory.light.overhead_src` | text |  | 15 s | none | default (every 5 s or on any change) | `vehicle.accessory.read` | self \| remote \| unknown: who changed it last |
| `accessory.light.underglow` | boolean |  | 15 s | none | default (every 5 s or on any change) | `vehicle.accessory.read` | On as the relay box reads its pin back (GPIO level, not proof the load has power) |
| `accessory.light.underglow_src` | text |  | 15 s | none | default (every 5 s or on any change) | `vehicle.accessory.read` | self \| remote \| unknown: who changed it last |
| `accessory.aux.fan` | boolean |  | 15 s | none | default (every 5 s or on any change) | `vehicle.accessory.read` | On as the relay box reads its pin back (GPIO level, not proof the load has power) |
| `accessory.aux.fan_src` | text |  | 15 s | none | default (every 5 s or on any change) | `vehicle.accessory.read` | self \| remote \| unknown: who changed it last |
| `accessory.aux.1` | boolean |  | 15 s | none | default (every 5 s or on any change) | `vehicle.accessory.read` | On as the relay box reads its pin back (GPIO level, not proof the load has power) |
| `accessory.aux.1_src` | text |  | 15 s | none | default (every 5 s or on any change) | `vehicle.accessory.read` | self \| remote \| unknown: who changed it last |
| `accessory.aux.2` | boolean |  | 15 s | none | default (every 5 s or on any change) | `vehicle.accessory.read` | On as the relay box reads its pin back (GPIO level, not proof the load has power) |
| `accessory.aux.2_src` | text |  | 15 s | none | default (every 5 s or on any change) | `vehicle.accessory.read` | self \| remote \| unknown: who changed it last |
| `accessory.aux.3` | boolean |  | 15 s | none | default (every 5 s or on any change) | `vehicle.accessory.read` | On as the relay box reads its pin back (GPIO level, not proof the load has power) |
| `accessory.aux.3_src` | text |  | 15 s | none | default (every 5 s or on any change) | `vehicle.accessory.read` | self \| remote \| unknown: who changed it last |
| `accessory.aux.4` | boolean |  | 15 s | none | default (every 5 s or on any change) | `vehicle.accessory.read` | On as the relay box reads its pin back (GPIO level, not proof the load has power) |
| `accessory.aux.4_src` | text |  | 15 s | none | default (every 5 s or on any change) | `vehicle.accessory.read` | self \| remote \| unknown: who changed it last |
| `accessory.horn` | boolean |  | 15 s | none | default (every 5 s or on any change) | `vehicle.accessory.read` | On as the relay box reads its pin back (GPIO level, not proof the load has power) |
| `accessory.horn_src` | text |  | 15 s | none | default (every 5 s or on any change) | `vehicle.accessory.read` | self \| remote \| unknown: who changed it last |
| `accessory.garage.door` | boolean |  | 15 s | none | default (every 5 s or on any change) | `vehicle.accessory.read` | On as the relay box reads its pin back (GPIO level, not proof the load has power) |
| `accessory.garage.door_src` | text |  | 15 s | none | default (every 5 s or on any change) | `vehicle.accessory.read` | self \| remote \| unknown: who changed it last |

### `relay.*`

| Key | Type | Unit | Stale after | Logged in sessions | Log sampling | Native scopes | Meaning |
|---|---|---|---|---|---|---|---|
| `relay.link` | text |  | no age limit | none | default (every 5 s or on any change) | `vehicle.accessory.read` | off \| sim \| bridge \| ready \| yielded \| unbound \| wrong_box \| misconfigured \| offline |
| `relay.transport` | text |  | no age limit | none | default (every 5 s or on any change) | `vehicle.accessory.read` | usb \| none: the box is wired to a head-unit USB port (USB-only) |

### `mesh.*`

| Key | Type | Unit | Stale after | Logged in sessions | Log sampling | Native scopes | Meaning |
|---|---|---|---|---|---|---|---|
| `mesh.link` | text |  | no age limit | none | default (every 5 s or on any change) | `mesh.summary.read` | off \| ready \| offline: the mesh radio (the relay box) |
| `mesh.unread` | number |  | no age limit | none | default (every 5 s or on any change) | `mesh.summary.read` | Unread direct messages in the head-unit history |
| `mesh.unread_broadcast` | number |  | no age limit | none | default (every 5 s or on any change) | `mesh.summary.read` | Unread broadcasts (Everyone) in the head-unit history |
| `mesh.last_sender` | text |  | no age limit | none | default (every 5 s or on any change) | `mesh.summary.read` | Petname or short id of the newest DM sender (broadcasts never set it); null when none |
| `mesh.peers` | number |  | 30 s | none | default (every 5 s or on any change) | `mesh.summary.read` | Mesh peers the box can hear |

<!-- /generated -->
