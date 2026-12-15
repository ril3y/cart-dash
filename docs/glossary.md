# Glossary

Words that mean something specific in this repo.

| Word | Meaning |
|---|---|
| **Bus** | `VehicleBus` (`packages/vehicle_bus`): the latest value of every named key, with subscriptions. Almost all live vehicle data the dash shows comes from it. Exceptions: weather, messages and history have their own stores, and the Controller app's live diagnostics read the controller through the backend directly (`readControllerLive`, `apps/cart_dash/lib/src/controller/controller_store.dart`). |
| **Key** | One named value on the bus, such as `drive.speed_mph`, with a type, a unit and a max age. List: `docs/reference/bus-keys.md`. |
| **Namespace** | A key's prefix (`drive`, `battery`, `charger`, …). Mini-app capabilities can grant a whole namespace. |
| **Role keys** | Keys that mean the same on any cart whatever device fills them, above all `battery.*`. Device keys (`pack.*`, `charger.*`, `ctrl.*`) are one device's own view. |
| **Signal** | A key's value with its quality (`live`, `stale`, `sim`, `replay`), time and source. |
| **Stale** | A value older than its key's max age, or from a source whose link dropped. Shown greyed, never as current. |
| **Scope** | A native read permission over some keys, with a rate cap, used by built-in subscribers. No scope grants a write. List: `docs/reference/scopes.md`. Mini apps use manifest grants (`bus.read…`) instead. |
| **Writer** | `BusWriter`, the one object allowed to publish to the bus; `cart_core` holds it. |
| **Source** | Code in `cart_core` that reads one device and publishes its keys (`ExcarBusSource`, `ChargerBusSource`, …). |
| **Source mode** | Where a source's data comes from: `sim`, `replay`, `bridge` or `live` (the relay box has `off`, `sim`, `live`). Not every source supports every mode in the app: see `docs/architecture.md`. |
| **Driver** | A package that speaks a device's protocol (`excar_*`, charger-kit's `lester_*`, `bm2_client`). Only `cart_core`, `cart_ble`, `cart_mesh` and other drivers may import one; the boundary test knows drivers by name, so a new family must be added to it. |
| **Connector** | An opaque object the app hands to `cart_core` to reach real hardware (`SerialConnector`, `ChargerConnector`, `MeshConnector`, `BridgeConnector`). |
| **Port** | A claim-once command path from the backend (`ChargerCommandPort`, `AccessoryCommandPort`, `BoxAdminPort`, `MeshMessagePort`, the drive-mode service). `DashController` claims each and passes it only to the screens and services that need it (`docs/safety.md`). |
| **Confirmed intent** | Proof that the driver held a confirm control on the built-in Charging screen; needed for every charger command. |
| **Backend** | `DashBackend` (`apps/cart_dash/lib/src/backend.dart`): the app's handle on a running core, rebuilt when a source mode or active hardware changes. Its read-only device inventory shows what is fitted and available. |
| **Head unit** | The Android screen in the cart. `HeadUnit` classes describe each platform (`apps/cart_dash/lib/src/head_unit/`). The owner's is a QF-platform K706. |
| **Cart profile** | `apps/cart_dash/assets/cart/cart_profile.json`: what differs per cart, as data. |
| **EXCAR** | The motor controller's cable and protocol (the owner's Tercel controller). Read-only by default. |
| **Lester** | The owner's battery charger, reached over Bluetooth LE. |
| **Relay box** | An optional USB box (a BattleMesh node) that switches lights and accessories and carries the mesh radio. |
| **Mesh** | The LoRa radio network the relay box joins (BattleMesh); Messages uses it. |
| **Built-in app** | An app compiled into the dash: an `AppEntry` in `apps/cart_dash/lib/src/registry.dart`. |
| **Mini app** | An app as data (manifest plus a Remote Flutter Widgets UI) loaded at run time; read-only (`docs/mini-apps.md`). |
| **Theme** | How the dash looks: a day and a night palette and a scene behind the cart (`ThemePack`). Built in (Classic, Island) or a theme file (Synthwave); every theme meets contrast rules (`docs/themes.md`). |
| **Session** | A stretch of time `cart_log` records, such as one charge or one trip, with samples and a summary. |
| **Charge history** | The charger's own list of past charges, read from the device and imported into `cart_log` (on since 2026-12-15, `kChargeHistoryImport`). A record is matched to a dash session only when a clock check covers it; otherwise it stays unresolved. |
| **Clock check** | Comparing a device's or the dash's clock with the head unit's hardware clock, so times from different clocks can be compared. |
