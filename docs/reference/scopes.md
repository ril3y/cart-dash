# Read permissions

Cart Dash has two separate permission systems for reading the vehicle bus.
They use different names; a name from one is rejected by the other.

| | Mini-app manifest capabilities | Native bus scopes |
|---|---|---|
| Who uses it | drop-in mini-apps (`docs/mini-apps.md`) | Dart code that calls `VehicleBus.subscribe` |
| Names | `bus.read`, `bus.read.<namespace>`, `bus.read.<namespace>.<name>` | `vehicle.drive.read`, `charger.status.read`, ... (table below) |
| Parsed by | `ReadScope.parse` in `apps/cart_dash/lib/src/miniapps/vehicle_read_api.dart` | `Scope.parse` in `packages/vehicle_bus/lib/src/scopes.dart` |
| An unknown name | the manifest is rejected (`ManifestException`) and the mini-app is skipped | `UnknownScopeException` |
| Rate | whatever the dash's own bus model gets (the native caps below) | the native caps below |

Neither system has a write permission. No grant reaches controller writes,
charger commands, charger profiles, the clock, labels, or raw BLE or
serial access.

## Mini-app manifest capabilities

A mini-app lists what it reads in its manifest's `capabilities`:

| Capability | Grants |
|---|---|
| `bus.read` | every bus key |
| `bus.read.<namespace>` | every key in one namespace, e.g. `bus.read.battery` |
| `bus.read.<namespace>.<name>` | one exact key, e.g. `bus.read.pack.voltage` or `bus.read.accessory.light.low_beam` |

The namespaces are the eleven in `docs/reference/bus-keys.md`. A namespace
or key that does not exist is rejected, and so is anything else, including
the native scope names. These are tested examples
(`apps/cart_dash/test/reference_docs_examples_test.dart` parses them with
the real manifest parser).

A manifest that is accepted:

```json example:manifest
{
  "id": "mini.low_beam",
  "name": "Low Beam",
  "icon": "bolt",
  "version": "1.0.0",
  "minHostVersion": 1,
  "capabilities": ["bus.read.battery", "bus.read.accessory.light.low_beam", "bus.read.drive.speed_mph"],
  "entry": "ui.rfw"
}
```

Capabilities that are rejected, one per line:

```text example:rejected
vehicle.drive.read
bus.read.engine
bus.read.drive.not_a_key
bus.write.drive
```

### Where the values appear

A mini-app sees only the keys it was granted, under
`data.bus.<namespace>.<rest of the key>`, each with `text`, `stale` and
`present`, and `value` and `unit` when the key has them (RFW data cannot
hold null, so an absent value or a unitless key such as `accessory.*`
leaves the field out; `apps/cart_dash/lib/src/miniapps/mini_app_pane.dart`).
The rest of the key is one name even when it contains dots, so quote it:
`accessory.light.low_beam` is `data.bus.accessory."light.low_beam"`. The
same test compiles this example and renders it in the dash with the low
beam on:

```text example:rfwtxt
import core.widgets;
import cartdash;

widget root = VStack(
  children: [
    Stat(label: "Low beam", value: data.bus.accessory."light.low_beam".text,
         stale: data.bus.accessory."light.low_beam".stale),
    switch data.bus.accessory."light.low_beam".value {
      true: Label(text: "Low beam is on"),
      default: Label(text: "Low beam is off"),
    },
  ],
);
```

## Native bus scopes

`VehicleBus.subscribe(patterns, scopes: ..., maxHz: ...)` takes a set of
these scopes. Without one it gets all of them, which is what every
subscriber in the app uses today, including the dash's own bus model
(`apps/cart_dash/lib/src/bus_model.dart`) that feeds the screens and
mini-apps. The caps apply either way:

- a pattern naming a key no granted scope covers throws `ScopeViolation`;
- the rate for a key is the highest cap among the scopes that grant it,
  never above the ceiling below; a subscription runs at the lowest rate
  among its keys.

The table below is generated: run `dart run tool/gen_docs.dart` in
`packages/repo_docs` after changing a scope.

<!-- generated: scopes -->

10 scopes. A subscriber never gets more than 10 Hz on any key, whatever its scopes allow.

| Native scope id | Grants | Rate cap | Keys granted |
|---|---|---|---|
| `vehicle.drive.read` | `drive.*` | 10 Hz | 9 |
| `vehicle.pack.read` | `pack.*`, `battery.*` | 5 Hz | 21 |
| `vehicle.thermal.read` | `ctrl.igbt_temp_c`, `ctrl.motor_temp_c`, `ctrl.board_temp_c` | 1 Hz | 3 |
| `vehicle.faults.read` | `fault.*`, `ctrl.limit_reason`, `ctrl.active_fault_code` | 2 Hz | 6 |
| `vehicle.ctrl.read` | `ctrl.*` | 5 Hz | 14 |
| `charger.status.read` | `charger.*` | 2 Hz | 17 |
| `vehicle.body.read` | `body.*` | 2 Hz | 2 |
| `location.read` | `gps.*` | 5 Hz | 6 |
| `vehicle.accessory.read` | `accessory.*`, `relay.link`, `relay.transport` | 2 Hz | 28 |
| `mesh.summary.read` | `mesh.*` | 2 Hz | 5 |

Every key is granted by at least one scope.
<!-- /generated -->
