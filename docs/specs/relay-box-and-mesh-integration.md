# Relay box and mesh integration (design of record)

Status: design of record, 2026-10-23. Nothing here has been tested on hardware; the Waveshare boards have not arrived. It merges three competing designs: "console-first" (D1), "device-model-first" (D2) and "security-and-UX-first" (D3). Claims the designs disagreed on were re-checked against the code. Section 10 records each resolution and the file evidence behind it. **(verify)** marks things only the bench can settle.

Revised the same day after a completeness review against both repos. That pass corrected several claims (USB latency, the BLE default, the restore rule's ACC input, which BM2 packages exist) and added the failure modes in section 13.

**Revision 2026-10-24 (owner decisions).**
- **BM2 is BM2.** Cart Dash works with BattleMesh as it is: current main, plus the board-port branch (BM2's own hardware support) and the BLE PIN pairing (BM2's own security option (b)). Every firmware change this design used to ask for (old F1–F12) is gone. Each is now a Cart Dash-side mitigation or a documented limit (section 2). The ones that would also be genuine BM2 improvements are listed in Appendix A, and nothing in the design depends on them.
- **Box power = ACC.** Key off means the box is unpowered and every load is off. Loads are wired to the relay **NO** contacts only.
- **Nothing turns on at boot.** Relays change only on an explicit command. Restore after a restart is opt-in per channel, off by default.
- **The head unit may use BLE or USB.** Same console session, two transports, chosen in Settings › Devices.
- **BLE security = static PIN pairing** (in progress on the board branch).
- **CH5/CH6 are `RELAY_5`/`RELAY_6`**, added by the board port. The `EXT_0`/`EXT_1` workaround is gone.
- **New section 3, Accessory service.** Apps address semantic accessories, never relay roles or transports. Sections 3–12 of the previous revision are renumbered 4–13.

**Revision 2026-10-27 (bench facts and the first build).** The relay board is on the bench with BM2 flashed, and P0 plus the relay half of P1 are built on `feature/relay-box` (section 14). Bench facts settle several **(verify)** items; each is marked "settled 2026-10-27" where it stands:
- The box enumerates as 0x303A:0x1001 with product string "Heltec WiFi LoRa 32 (V3)" (inherited from the core variant) and serial = its Wi-Fi MAC in hex. In ROM download mode it is "USB JTAG/serial debug unit" instead; Cart Dash never opens that.
- `control gpio list` returns `RELAY_1..6` on pins 1, 2, 41, 42, 45, 46. All six relays click on USB power alone, one at a time, with `control gpio pulse RELAY_n 1 <ms>` (reply `RELAY_n (pin P): 0 -> 1 (pulse 1000ms)` then `Will auto-revert to 0 after 1000ms`); `control gpio read RELAY_n` answers `RELAY_n (pin P): 0|1` in text mode.
- `identity` answers `publicKey: <64 hex>` / `nodeId: <16 hex>` (text mode).
- `send <text>` answers `[INF][DM] Broadcast sent (N bytes, TTL=4, counter=…)`; the receiving node logs `[EVT] DM.BC_RX seq=… src=<16hex> len=… hex=…`, `[BC] From <16hex>: <text>` and `[EVT] INBOX.RX rec=1 src=<8hex> len=… unread=1`. Cart Dash drains the inbox on `[DM]`/`[BC]` and on `INBOX.RX`.
- DTR high with RTS low gives console output and does not reset the box.
- Known BM2 bugs, being fixed separately: `ble mode off` reboots the box, and OTA download fails while BLE advertises. So the ConsoleGuard never sends `ble mode` (it was already on the never-sent list).

**Owner decisions 2026-10-27.**
- **USB-only.** The relay box is wired to a head-unit USB port; Cart Dash never talks to it over BLE. The NUS transport is removed from scope (not deferred), and so are the transport choice, BLE pairing and forget in Settings, `pairing_lost`, and BLE reconnect/backoff. `relay.transport` is `usb|none`. The box's BLE stays compiled in but is set `ble mode off` on the bench; the status card shows the BLE console as a read-only fact (off expected, PIN set warned, open red).
- **One USB host port, shared.** The box shares the head unit's host port, through the hub, with the EXCAR FTDI cable. The 2026-10-27 trap where the port came back in device mode after a reboot (`persist.sys.qf.usb.debug`) takes the box down too; when the port lists no USB devices at all, Cart Dash says "No USB host" (Lighting header, status card, a sticky notice) instead of a plain "offline".
- **Firmware:** a separate fix is making the box's USB console stop blocking when the host closes the port. Cart Dash's transport always drains while open and closes cleanly (DTR drops), whichever comes first.
- **Relays get functions.** Each relay is given a function from the catalog (running lights, low beams, high beams, LED rope lights, …) in Settings › Relay box. The function's confirmed state is the bus key `accessory.<id>`, published from the box's readback (never from the tap), and the rest of the dash subscribes to it: the launcher draws the lights on the cart and shows cluster telltales (section 3, section 8).

Repos: Cart Dash `/Volumes/External/projects/binextool/cart-dash`; BattleMesh 2.0 (BM2) `/Volumes/External/projects/battlemesh2`, board port in the worktree `/Volumes/External/projects/battlemesh2-wt-relay6ch` (branch `feat/board-waveshare-relay6ch`). BM2 file:line citations refer to that branch at `74f92b6` unless stated otherwise.

---

## Answers

**1. "Lighting is an app. How does it know to talk to the box? Over BLE?"**
- The Lighting pane never talks to a radio or a cable, and it never names a relay.
  - It reads accessory state keys (`accessory.light.headlights`, …) from the bus.
  - It sends commands for **accessory ids** (`light.headlights`, `light.overhead`, `horn`) through an **`AccessoryCommandPort`**. `DashController` claims that port once and hands it only to built-ins, the same way `ChargerCommandPort` works today (section 3).
- `cart_core` owns a single BM2 console session to the box. It runs **over USB or BLE**, whichever the owner picks in Settings › Devices (USB preferred when attached, BLE otherwise, or pinned). The apps cannot tell which. **Superseded 2026-10-27: USB-only; there is no BLE link.**
- The box is **bound** to the cart by its BM2 `nodeId` plus its public-key fingerprint, which the user confirms once with a hold. Any other box is ignored for writes. **2026-10-27: no hold; the first box on the cart's USB that provisions cleanly is bound on its own (section 6.1).**
- An **accessory map** in Settings › Devices (Cart Dash's own settings, nothing stored on the box) says which accessory is which channel: `light.headlights` → `RELAY_1`, `light.overhead` → `RELAY_2`, and so on.
- The relay box's own readback is the only truth:
  - The readback is the **GPIO pin level** (`digitalRead`, `cli/commands/ControlCommand.h:728-746`). It does not prove that the contact closed or that the load has power. A dead coil or a blown branch fuse still reads "on". For headlights, the head unit's ILL wire is a real load sense (section 3).
  - Every tap sends an absolute `write`, never a `toggle`.
  - The tile shows "pending" until the box confirms the new level.
  - If the phone (over the mesh) and the dash both write, the last write wins. The tile says "Changed remotely". BM2 does not report who changed a pin, and this design does not ask it to, so naming the source is a documented limit.

**2. "The overhead LED strips go on the relays?"**
- **On/off: yes.** One relay channel switches the strip's fused 12 V feed.
- **Colour and effects: none.** Owner decision (2026-10-24): the strips are plain on/off. One relay, no strip controller, no protocol.
- Wire the headlights **in parallel with the factory switch**, so the physical switch can always turn them on.
- Wire every load to the relay's **NO** contact, never NC (section 9).
- Switch only 12 V circuits, never 48 V pack loads.

**3. "Then the messaging?"**
- Yes. The relay box carries the LoRa hat, so **it is the cart's mesh radio**. Its node identity is the cart's identity on the mesh.
- A new **Messages** app uses the same console session (USB or BLE): `inbox since`, `send`, `dm send`, live `[DM]`/`[BC]` lines, and delivery/read receipts.
- The box is on ACC, so **the cart is off the mesh while parked**. Messages meant for the owner arrive on the phone's own BM2 node. The head unit keeps the cart's history.
- History is stored on the head unit, because the box inbox is RAM-only (32 records) and is lost on reboot and at key-off.
- No driving lockout for Messages (owner, 2026-10-27): typing and message text work the same parked or moving. Design of record: `2026-10-27-messages-app.md`.
- Message text is restricted to printable ASCII, up to 120 bytes. This is a safety rule: a stray CR in a message would run a second console command (section 5).

**4. "USB: BM2 supports USB and commands, so we could run the whole thing wired, right?"**
- **Yes, and BLE works too.** The head unit runs the same BM2 console over either link. Settings › Devices picks: USB when the cable is attached, BLE otherwise, or the owner pins one. **Superseded 2026-10-27: the owner chose USB-only; the box's BLE console is off.**
- **Same console.** The board's USB-C goes straight to the ESP32-S3's native USB, which carries the same BM2 console as BLE (Nordic UART service). Every CLI verb runs on both (`docs/waveshare-relay-6ch-bringup.md:100-110` on the branch).
- **Trust.**
  - USB is `LOCAL_SERIAL`, someone physically at the node.
  - BLE gets no console bytes until the link is an LE Secure Connections, bonded, MITM link made with the box's static 6-digit PIN (in progress on the board branch, section 2.1). After that it has the same console powers as USB, except `ble pin` and `ble bonds clear`, which are USB-only.
- **Pairing.** The PIN is set over USB on the bench (`ble pin <6 digits>`). The box does not advertise until a PIN is set. The head unit (or a phone) shows the OS PIN prompt once, and the bond persists.
- **The phone controls the cart through the mesh**, not by BLE to the box: its own BM2 node sends signed `control send` directives. A bonded phone *can* open the box's BLE console directly, but that collides with the head unit (single console, below), so it is a bench and service path, not the everyday one.
- **USB-specific items** (they do not apply to BLE):
  1. **Line handling.** BM2 does not disable arduino-esp32's USB reset hooks, so a 1200-baud line coding or the DTR/RTS "reset dance" reboots the box into the ROM loader and drops every relay (`USBCDC.cpp:193-233`, `:257`, arduino-esp32 2.0.17; BM2's own note: `docs/waveshare-relay-6ch-bringup.md:134`). Cart Dash sets RTS low, then DTR high, once, never raises RTS and never sets 1200 baud. Without DTR high the board sends nothing.
  2. **Power.** Power the box from fused ACC 12 V and block USB VBUS, so the head unit's port never feeds six relay coils.
  3. **Ground loop.** Use a USB full-speed isolator (ADuM3160 class). It handles the ground loop and VBUS together, given the line errors already seen on the EXCAR cable.
  4. **Ports.** Count the head unit's free USB-A ports; it may need a hub. BLE needs no port.
  5. **A host that stops reading.** In arduino-esp32 2.0.17, `USBCDC::write` busy-loops with no timeout while DTR is high and the host is not draining (`USBCDC.cpp:388-410`). The `[DM]` lines are printed from the NodeTask, which also ticks the pulse timers (`tasks/NodeTaskImpl.cpp:640`) and sits under a 5 s panic watchdog. So a head unit that freezes with the port open can stall the box, which reboots within about 5 s with every relay dropped. Owner accepts this edge (2026-10-24): the head unit and the box are both on ACC, so the head unit can never sleep with the box powered; only a freeze while the key is on remains, and the factory headlight switch still works then. BM2 documents this as "the host must keep reading" (`docs/waveshare-relay-6ch-bringup.md:128`). Cart Dash's USB transport always drains the port, even while the session is yielded, and closes the port before sleep. A frozen head unit remains a handled failure mode (section 13). The BLE console drops output into a ring instead of blocking, so BLE does not have this failure.
- **BLE-specific items:** the OS pairing prompt on the head unit, bond loss, reconnect and backoff, notification chunking of console lines, range, and sharing the head unit's BLE with the Lester charger (section 4.2, "NUS transport").
- **Reflashing in the cart.** BM2 leaves esptool's automatic reset into the bootloader enabled, so a laptop on the box's USB-C can reflash it. If an upload cannot reach the ROM loader, BM2's fallback is BOOT+RESET (`platformio.ini:823-825`). The enclosure question is Q10.
- **Both USB and BLE at once:** not as two command clients. Both channels share one output stream and one `json`/`log` state, so prompts and replies would collide. Cart Dash is the single console client; if another BLE central connects, the head unit yields (section 6.4).

---

## Scores (judging record)

| Criterion (1–5) | D1 console-first | D2 device-model-first | D3 security-and-UX-first |
|---|---|---|---|
| Correctness against the code | 4 | 4 | 4 |
| Safety | 3 | 4 | 5 |
| Simplicity | 5 | 2 | 3 |
| Driver UX | 3 | 4 | 5 |
| Testability before the hardware arrives | 4 | 4 | 5 |
| **Total (of 25)** | **19** | **18** | **22** |

**Winner: D3**, used as the spine of this design. The following ideas are grafted in from the other two.

**From D1**
- Confirm every write with a JSON `control gpio read`, so no firmware change is needed.
- Automatically yield the console when `[BLE] client connected` appears.
- Use the Wireless Tracker now to de-risk USB and BLE on the head unit.
- Keep BM2 changes to a minimum. The 2026-10-24 revision goes further: none.

**From D2**
- Per-accessory policy, with momentary channels capped by `maxOn`.
- A `ProvisionProfile` in Cart Dash's console client.
- The octal-PSRAM pin clash check.
- The source badge on tiles, reduced to "Changed remotely".
- The NUS transport built on `flutter_reactive_ble`, now in v1.
- Dropped by the 2026-10-24 revision: `Serial.enableReboot(false)`, the product string and the USB serial number. They were BM2 changes; Cart Dash's line handling and the `identity` binding cover the same ground.

**Where each fell short**

D1:
- No outbound text sanitizer, which leaves a console-injection hole.
- Relies on `CONTROL.ACTUATE`, which only prints in debug builds at debug log level, and only for mesh directives.
- Says to put the device filter "next to the FTDI entry", but no `res/xml` exists yet.
- Its `EXT_0`/`EXT_1` placement for CH5/CH6 is obsolete: the board port declares `RELAY_5`/`RELAY_6`.

D2:
- Eight firmware changes listed as must-haves before anything ships.
- Firmware `restoreLast` is the wrong place for that policy: the box knows nothing about how long it was out, and nothing should turn on at boot.

D3:
- Its firmware JSON and event changes are listed as needed, but v1 does not need them.
- Its `RELAY_5/6` proposal turned out right; BM2 added the roles for its own board (`90e7f9c`).

---

## 1. Architecture

```
            ~~~~~~~~~~~~ LoRa 915 MHz BM2 mesh ~~~~~~~~~~~~
   owner's handheld BM2 node <~~ CTRL 0x1E (Ed25519 + SipHash) / DM / BC ~~> other nodes (e.g. garage node)
   (owner's phone runs the BM2 app over BLE to the HANDHELD; the cart box is off while parked)
                                 |
  +------------------------------+-------------------------------------------------+
  | RELAY BOX  Waveshare ESP32-S3-Relay-6CH + Pico-LoRa-SX1262, BM2 firmware as-is  |
  |  env waveshare_s3_relay_6ch      identity = cart's mesh identity                |
  |  CH1..6 = RELAY_1..6 (GPIO1,2,41,42,45,46), parked LOW at boot                  |
  |  BLE console: NUS, static-PIN LESC bond required; silent until a PIN is set     |
  |  USB: TinyUSB CDC, 0x303A:0x1001                                                |
  |  power: fused ACC 12 V -> XL1509 -> 5 V ; B0505S isolated coil supply           |
  +-----------+------------------------------------+-------------------------------+
              | USB-C  (optional)    BLE (optional)| dry contacts, NO only, 12 V branches, fused:
   [ADuM3160-class isolator, VBUS not passed]       |  CH1 headlights (parallel w/ dash switch)
              | USB-A (host)                        |  CH2 overhead strip feed, CH3..6 accessories
  +-----------+--------------------------------+    |
  | HEAD UNIT  QF001, Android 10, Cart Dash    |
  |  cart_mesh (Flutter): UsbNodeTransport (USB-only, owner 2026-10-27)
  |  cart_core (pure Dart): AccessoryService
  |     MeshNodeSession (console client: one session, one command queue, output demux)
  |     ConsoleGuard (per-port allowlist + text sanitizer)   BoxBinding (nodeId + key fp)
  |     providers: RelayBoxChannel, IllLightsSense, MeshRemoteNode, AndroidShortcut
  |     MeshService (inbox drain -> MessageStore, notifications)
  |     BusWriter -> accessory.*, relay.link, mesh.*, body.lights
  |     AccessoryCommandPort / MeshMessagePort / BoxAdminPort  (each claim-once)
  |  apps: Lighting + Home widgets <- AccessoryCommandPort; Messages <- MeshMessagePort;
  |        Settings > Devices <- BoxAdminPort; mini-apps: read scopes only
  +---------------------------------------------+
```

**Invariants carried over from Cart Dash:**
- Only `cart_core` holds the `BusWriter`.
- Only `cart_core` and its Flutter halves (`cart_ble`, new `cart_mesh`) import driver packages.
- `DashBackend` keeps no generic command method. Accessory control is the second command surface after the charger, so it gets its own claim-once port.

---

## 2. BM2 as Cart Dash finds it (no firmware deltas)

Cart Dash asks BM2 for nothing. This section lists the BM2 behaviour the design relies on, and the BM2 limits it designs around.

### 2.1 Existing BM2 behaviour relied on

**Board leg `waveshare_s3_relay_6ch`** (board-port branch, `fc38a0b`)
- Env `[env:waveshare_s3_relay_6ch]` (`platformio.ini:834`): `ARDUINO_USB_MODE=0`, `ARDUINO_USB_CDC_ON_BOOT=1`, `BM_FREQUENCY=915.0f`, `SX126X_DIO3_TCXO_VOLTAGE=1.8f` (assumed; 1.7 V is the fallback) **(verify)**.
- Enumerates as 0x303A:0x1001, inherited from the `heltec_wifi_lora_32_V3` core variant (`platformio.ini:820-823`). That VID:PID is shared with the Wireless Tracker and other S3 boards, and the product string is the core variant's ("Heltec WiFi LoRa 32 (V3)", serial = Wi-Fi MAC hex; settled 2026-10-27), so Cart Dash identifies the box by `identity`, not by USB descriptors.
- Radio on the hat: SCK 35, MOSI 36, MISO 37, NSS 14, BUSY 13, RST 12, DIO1 4 (`boards/waveshare_s3_relay_6ch/variant.h`).
- `userGpio` = `RELAY_1..6` on GPIO 1, 2, 41, 42, 45, 46, each flagged `unverified` (`board.cpp:153-163`). Active-high through a transistor with a 100k base pull-down, per the schematic. Settled 2026-10-27: `control gpio list` declares those six, and a pulse to 1 clicks each relay (active-high). Which terminal is CH1 is still to meter (P3).
- Power source `FORCE_MAINS` (`board.cpp:207`), no battery, `canLightSleep = false` (`board.cpp:198`).
- Module ESP32-S3-WROOM-1U-N16, no PSRAM, which keeps GPIO35–37 free for the radio (`board.cpp:45-47`). Checked on the can (Q2).

**`RELAY_5`/`RELAY_6` roles** (`90e7f9c`)
- `RELAY_5 = 0x14`, `RELAY_6 = 0x15` in the relay category (`features/control/GpioRole.h`). No wire change; firmware without them answers a signed `REFUSED_ROLE_UNDECLARED`.
- They map to `CTRL_CAT_RELAY` like `RELAY_1..4` (`CtrlAuthStore.cpp:121`, `CtrlAuthStore.h:85-89`). **All six relays are in one enrolment category.**

**Boot-time relay parking** (`90e7f9c`) — done, replaces the old F2 request
- `parkRelaysDeenergized()` drives every configured `RELAY_*` pin LOW as an output (`features/control/GpioRoleRegistry.cpp:236-253`), called from `initFeatures()` right after the registry initialises (`init/AppInit.cpp:1071-1080`), before any control path can actuate.
- That runs after `ESP32S3Platform::init()`'s wait of up to 3 s for a USB host (`platform/esp32s3/platform.cpp:294`). Until then the pins float, and the 100k base pull-downs hold every coil off (`board.cpp:136-140`) **(verify by scope at power-up, P3)**.
- Consequence for Cart Dash: the box always comes up with every relay off, and the console `pulse` (which reverts to the level it reads, `GpioPulse.cpp:42-51`) reads a defined 0.

**Pulse and write semantics after the branch review** (`74f92b6`)
- An explicit `write` or `toggle`, from the console or a mesh CTRL directive, **cancels any pulse in flight** on that pin (`ControlCommand.h:769-771`, `:794`; `CtrlDirectiveHandler.cpp:372-377`; `GpioPulse.cpp:62-63`, `:75-84`).
- A **remote** CTRL `PULSE` on a relay role always ends at 0 (`CtrlDirectiveHandler.cpp:387-396`). The console `pulse` still reverts to the level it read before pulsing.
- `MAX_PULSE_TIMERS` is 8, up from 4 (`GpioPulse.h:28`), so all six relays can pulse at once.
- A second console pulse while one is armed on the same pin is refused with the prose line "Pulse already active on this pin (or no free timer slot)" (`ControlCommand.h:842-843`). This design calls that `PIN_BUSY`.

**BLE console with static PIN pairing** — in progress on the board branch (BM2's own option (b), `docs/ble-console-security.md:99-120`)
- Intended behaviour, which this design is written against:
  - `ble pin <6 digits>`, `ble pin clear` and `ble bonds clear` are USB-only.
  - With a PIN set, the NUS console needs an LE Secure Connections, bonded, MITM link made with that static passkey. The OS shows the PIN prompt once; the bond persists. Unauthenticated links get no console bytes.
  - On the relay board, BLE is enabled by default but does not advertise until a PIN is set (`bleRequiresPasskey`). This replaces the branch's current `defaultBleMode = OFF` (`board.cpp:244`).
- Known weakness: a static passkey does not protect a sniffed pairing. Someone who records the one-time pairing exchange can brute-force the 6 digits offline and then decrypt or impersonate. Pair in a quiet place, once.
- Until that lands, the shipped branch has BLE off by default and an unpaired console if someone turns it on; Cart Dash treats "BLE on and no PIN" as a red alarm (section 6.1).
- Other consoles: the TCP console (`wifi tcp start`) has the same powers as USB and no gate (`docs/waveshare-relay-6ch-bringup.md:104-110`). Cart Dash never sends `wifi` (section 5), and the bench checklist leaves TCP off.

**Console facts**
- Boot output reaches USB only if the head unit has the port open (DTR high) during the up-to-3 s boot wait (`platform.cpp:294`). Anything printed while DTR is low is dropped (`USBCDC.cpp:377`).
- With RTS low, `Serial` stays false (it needs DTR and RTS high, `USBCDC.cpp:236`, `:441-446`), so the boot wait always runs its full 3 s; output still flows because `write` checks TinyUSB's DTR state. Settled 2026-10-27: DTR high with RTS low gives output and does not reset the box.
- The CLI task polls its input every 100 ms (`tasks/CliTaskImpl.cpp:118`).
- Max line 576 bytes (`cli/ConsoleLineReader.h:60`). `docs/serial-api.md:41` still says 127; the code wins.
- The BLE console asks for an ATT MTU of 247 and notifies in chunks of `min(mtu-3, 180)` bytes (`platform/esp32s3/BleConsole.cpp:37`, `:169-170`). Its TX ring drops output when no one reads; it never blocks.
- `identity` emits `publicKey` and `nodeId` (`cli/commands/IdentityCommand.h:42-43`).
- `control auth add` with no mask defaults to `CTRL_CAT_ALL` (`ControlCommand.h:414`).

### 2.2 BM2 limits and the Cart Dash answer

| Limit in BM2 as it is | Cart Dash answer |
|---|---|
| USB console blocks on a host that stops reading (`USBCDC.cpp:388-410`) | USB transport always drains; closes the port (DTR low) before sleep; a frozen head unit is a handled failure (box reboots, all relays off, section 13). Owners with a flaky head unit pick BLE |
| USB reset hooks are live (1200 baud, DTR/RTS dance) | Fixed line discipline: RTS low, DTR high once, never 1200 baud, never touch the lines again (section 4.1) |
| `control gpio write|toggle|pulse` reply in prose, even in JSON mode (`ControlCommand.h:778`, `:804`, `:838`) | Confirm every write with a JSON `control gpio read` |
| No change events and no source attribution for GPIO changes (`CONTROL.ACTUATE` is debug- and instrumentation-gated, `TestEvents.h:33-57`, and mesh-only, `CtrlDirectiveHandler.cpp:347`) | Poll; the tile says only "Changed remotely" |
| No `bootCount`, `uptime` or `resetReason` in `status` | Reboot is detected by USB re-enumeration (`PortGone`), BLE disconnect, and the inbox `highWater` dropping |
| One console context shared by USB and BLE (one output stream, one `json`/`log` state) | Cart Dash is the single console client; it yields on `[BLE] client connected`; the phone uses the mesh |
| Remote policy is per category, and all six relays are one category | Enrolment mask plus the head-unit `maxOn` watchdog and `lockWhileMoving` re-assert (sections 6.3, 6.6) |
| No firmware restore, no ACC input | Head-unit restore policy, opt-in per channel, off by default (section 6.4) |
| Box inbox is RAM-only, 32 records (`board.cpp:210`) | History lives on the head unit |
| No LED colour control | Not needed: the strips are plain on/off (owner, 2026-10-24) |
| Labels, kinds and policy are not stored on the box | They live in Cart Dash's accessory map, which is where they belong |

### 2.3 Not asking BM2 for

Everything in the old must-have and should-have lists: `enableReboot(false)`, USB product string and serial number, non-blocking USB output (old F2b), the docs fix (old F3), `GPIO.CHANGED` events (F4), JSON replies (F5), `control gpio state` (F6), `status` boot fields (F7), per-channel console contexts (F8), BLE auth tiers (F9, superseded by BM2's own PIN pairing), a `strip` feature (F10), per-role remote policy (F12), firmware `restoreLast`, and pulse retrigger. Those that would also be genuine BM2 improvements are in Appendix A.

---

## 3. Accessory service (how apps address the box)

**Apps address accessories, not hardware.**
- An accessory has a semantic id, its **function**, from a closed catalog (`Keys.accessoryIds` in `vehicle_bus`, defaults in `cart_core`'s `AccessoryCatalog`): `light.low_beam`, `light.high_beam`, `light.running`, `light.rope` (LED rope or strip), `light.overhead`, `light.underglow`, `aux.fan`, `aux.1..4`, `horn`, `garage.door` (2026-10-27: `light.headlights` became `light.low_beam`, and high beams, running lights and rope lights were added).
- **The function's state is a signal.** `accessory.<id>` goes true only after `control gpio read` confirms the pin (never on the tap); `accessory.<id>_src` says `self`, `remote` or `unknown`. Consumers subscribe through the bus like any other cart fact: the stage cart draws the lights (low-beam glow, longer and brighter high beams, amber running lamps, the overhead strip, a rope or underglow pool on the ground), the status bar shows cluster telltales (running lights and low beams green, high beams blue) only while the function is bound, fresh and on, `body.lights` follows `light.low_beam` while the ILL input is not live, and mini apps read them with `vehicle.accessory.read`. Edge events, if one is ever needed (a chime), are derived from the key's transitions in one place, not published separately.
- Catalog defaults: low and high beams are a tap to turn on and a hold to turn off while moving (`lockWhileMoving`), and stay off the Home widget; the horn is momentary and guarded; the garage door a guarded trigger; running, rope, overhead and underglow lights are comfort toggles offered on the Home widget. The owner can change any of it per relay.
- Apps never see relay roles, node ids or transports. Those live in the accessory map in Settings › Devices.
- Each accessory has a kind (`latching`, `momentary` with `maxOn`, or `trigger` with no readable state), a policy tier (below) and one provider binding.

**One `AccessoryService` in `cart_core`**
- It owns the single BM2 console session (USB or BLE) through `MeshNodeSession`.
- One command queue with two lanes: the user lane (taps) ahead of the poll lane.
- It demultiplexes console output:
  - `control gpio read` replies become accessory state (`accessory.<id>`).
  - `[DM]`/`[BC]` lines and `[EVT] DM.RECEIPT` go to `MeshService`, which feeds the Messages app and a shell-level notification banner.
  - `[BLE] client connected` / `disconnected` drive the session's yield state (section 6.4).

**Providers**

| Provider | What it does | Notes |
|---|---|---|
| `RelayBoxChannel` | One `RELAY_n` on the bound box: `write`, `pulse`, `read` | The main provider |
| `IllLightsSense` | Read-only headlight **load sense** from the head unit's ILL wire, already modelled as `LightsInput` → `body.lights` (`packages/cart_core/lib/src/lights.dart:5-16`, `:60`) | `light.headlights` shows the relay readback and, when live, "lamps on" from ILL. The ILL broadcast is still an M1 check in the main design |
| `MeshRemoteNode` | A remote BM2 node over the mesh, through the box's `control send <16hex> write|pulse <ROLE> …` (`ControlCommand.h:119`), e.g. a garage-door node | The remote node must have enrolled the box's public key (BM2's own `control auth add` on that node). About 2.6 s per directive. Works only while the cart's key is on. The console reply format for the result is **(verify)** |
| `AndroidShortcut` | An Android app shortcut or a hosted app widget (e.g. myQ), through `LauncherApps` shortcuts or an `AppWidgetHost` in the launcher | Kind `trigger`: no state, the tile says "Sent to myQ". Cart Dash is the HOME app (main design §6.1), so it can host widgets; the bind-widget permission on the QF001 is **(verify)** |

**Policy tiers**

| Tier | Who may act | How | Examples |
|---|---|---|---|
| Comfort | Built-ins and their Home widgets | Tap | Overhead LEDs, fan |
| Guarded | Built-ins only (no Home widget) | Hold or confirm; driving lockouts | Headlights off while moving, horn ("hold to sound"), garage door |
| Charger | The Charging screen only | Unchanged `ConfirmedIntent` (`packages/cart_core/lib/src/confirmed_intent.dart:8`, `:56`) | Start, stop, equalize |
| Controller writes | Nobody | Never | EXCAR stays read-only |

**Mini apps stay read-only in v1.**
- Consistent with `scopes.dart` ("deliberately no write scope", `packages/vehicle_bus/lib/src/scopes.dart:7-9`) and the main design §5 (rfw bundles are data-only, §5.1; APKs launch-only with no vehicle data, §5.3; no write vocabulary, §5.4).
- They may get `vehicle.accessory.read` (accessory state keys and `relay.link`) and `mesh.summary.read` (the unread count and the last sender's name). Never message bodies.
- Built-ins register through the `AppEntry` registry (`apps/cart_dash/lib/src/builtins.dart`, `builtin.lighting` at `:121`; `registry.dart:15`). The command ports are handed out by id there, never through a scope.

**Automations: per-light rules** (owner, 2026-10-27; Q12 reversed for switched lights). Signals in, decisions in Lighting, switching in the relay layer: the charger publishes charging (`charger.ac_present`, `charger.charging`), ILL publishes the headlights (`body.lights`), the darkness source publishes dark (`SunDarkness`, civil dusk to dawn from the cart's position; a lux sensor on the box can be another `DarknessSource` later). The **Lighting app** (`apps/cart_dash/lib/src/lighting/`) subscribes, decides, and issues the same command a tap would (`AccessorySurface.automation`); the relay layer stays dumb (functions → relays → USB commands through `AccessoryService`), so the readback, the bus signals and the policy are unchanged. Ticked on bus changes, no timer of its own.
- **Which lights:** every **switched** light (a latching relay-box function: running, rope, underglow, overhead, aux…). Never the headlights, even if mapped to a relay: they are the cart's own (below). Momentary functions (horn) have no rules.
- **Rules, per light, in Lighting › Automatic (chips):**
  - **On when** (any): Key on · Headlights on (ILL) · Dark (dusk to dawn).
  - **Off when** (any, wins over On): Charging (plugged in, charging or done; a stale charger is not charging) · Headlights off (only when ILL is sensed).
  - With On rules the light follows them (off when none holds). With only Off rules it is switched off while one holds and otherwise left alone. No rules = manual only.
- **Defaults:** running lights On when Key on, Off when Charging (leave ACC on while charging and they go off; unplug and they come back). Everything else: no rules.
- **A manual change wins** (a tap, the Home widget, a remote: a readback change Lighting did not ask for) until one of that light's own rule inputs next changes; an input it does not read does not release it.
- **All lights off holds every light off until the next key-on** (the owner rides a ferry at night): no rule relights anything before then.
- **Key-on** is the box becoming ready after at least 30 s away, or the first ready after the head unit starts; each key-on counts as a change of the Key on input. A short drop (a USB glitch, a box restart) is neither a key-on nor a manual change.
- **No headlight automation.** The cart's own hand control switches the headlights through its factory relays and stays in charge; the dash only senses the low beams (below). (An auto-headlights rule was built and withdrawn the same day; the dusk-to-dawn source stays, for the Dark rule.)
- Lighting shows one short line per light whose rule holds: "Running lights · on with the key", "Running lights · off while charging", "Rope lights · on after dark", "Rope lights · manual for now", "All lights off until the next key-on".

**Sensed and switched lights (owner, 2026-10-27).** A light function is either **switched** (on a relay) or **sensed** (read only). `light.low_beam` is sensed from the head unit's ILL input on the headlight feed (`body.lights`), never switched: its telltale (green, on every screen like the parking brake), the night theme and dim, and the cart art's low-beam glow all follow ILL, and Lighting shows it as a read-only tile ("Low beams · From the dash switch"). High beams are not sensed yet; a relay-box input can be another sensed source later (`SensedInput`), with no UI for it now. `body.lights` is ILL only: there is no relay fallback for the headlights.

**Running lights on the box, wired NC (owner, 2026-10-27).** Today the running lights are hard-wired to ACC and always on. They move onto the box (default CH1), **wired through the relay's NC contact with the channel inverted** (`activeLow`, "Wired through NC (inverted)" in the editor): with the coil off (box or head unit dead, booting, being flashed) NC is closed and the lamps are on as today (fail-on); the dash turns them off by energising the coil. The readback, the `accessory.light.running` signal, the telltale, All lights off and the rules all use the lamp's state, not the coil's. This is the one exception to the NO-only install rule (section 9), and only for loads that must fail on.

**Default map (owner, 2026-10-27):** CH1 running lights (inverted, NC), CH2 rope lights, CH3–CH6 unassigned (the owner maps them); low beams sensed from ILL.

---

## 4. Cart Dash changes

### 4.1 BM2 console client (in cart-dash, no BM2 repo changes)

**None of the BM2 packages this design used to rely on exist.** `battlemesh2/packages/` does not exist; the console code lives in the single Flutter app at `battlemesh2/app/lib/{transport,protocol,session}`. That app already has:
- `UsbSerialTransport`, which knows 0x303A:0x1001 (`Bm2UsbIds`) and drives DTR low and RTS low on open;
- `usb_attach_watcher.dart`, `boot_detector.dart` and `MockTransport`;
- the app's own `android/res/xml/device_filter.xml`;
- `text_ascii.dart`, which only folds smart punctuation back to ASCII. It is **not** the CR/LF sanitizer that section 5 needs.

Under "BM2 is BM2", Cart Dash does not ask BM2 to split its app. It ports what it needs into its own package:

**`cart-dash/packages/bm2_client` (pure Dart)**
- Ported from the BM2 app with attribution: `NodeTransport`, `TransportCaps`, typed errors, `MockTransport`; LineFramer, LineClassifier, parsers, models; CommandRunner, NodeSession, Poller.
- New: `ProvisionProfile` (`json on`, `log info`, `identity`, `status`, `ble`, `control gpio list`; lower log volume means fewer log lines spliced into JSON replies, the "torn renders" in BM2's `sim/host/cli_render.py`), and `testing/FakeNode` (section 7).
- A parity test replays BM2's own framer and runner fixtures (copied, with their source commit recorded), so drift from BM2 shows up as a failing test.
- SDK constraint `>=3.8.0` (null-aware list elements, as in BM2's `command_runner.dart`).
- If BM2 ever extracts these packages on its own (Appendix A), Cart Dash switches to path dependencies and deletes the port.

### 4.2 cart-dash packages

**`vehicle_bus`**
- Namespace `accessory`: `accessory.<id>` (bool, readback, `maxAge` 15 s) and `accessory.<id>_src` (`self|remote|unknown`) for every catalog id.
- Namespace `relay`: `relay.link` (enum: `off|sim|bridge|ready|yielded|unbound|wrong_box|misconfigured|offline`) and `relay.transport` (`usb|ble|none`).
- Namespace `mesh`: `mesh.link`, `mesh.unread` (unread DMs), `mesh.unread_broadcast` (unread broadcasts), `mesh.last_sender` (petname or short id of the newest DM sender; broadcasts never set it), `mesh.peers` (int, `maxAge` 30 s). Amended 2026-10-27 by the Messages spec (`2026-10-27-messages-app.md` §10).
- Scopes `vehicle.accessory.read` (`accessory.*`, `relay.link`) and `mesh.summary.read` (`mesh.*`), both at 2 Hz.
- **No write scope and no message bodies on the bus.**

**`cart_core` (pure Dart)**
- New: `AccessoryService`, `MeshNodeSession`, `ConsoleGuard`, `BoxBinding`, the providers (section 3), `MeshService`, the `MessageStore` interface, `AccessoryMap` (ids, kinds, tiers, provider bindings, polarity), the three gates/ports, and `RelayHeadlightsInput` only as a fallback when ILL is not live.
- `CartCore.create(...)` takes an opaque `MeshConnector`, and starts and stops it in `start()`/`stop()`.
- Path dependency: `../bm2_client`.

**`cart_mesh` (new, Flutter)**
- The only mesh package that bears plugins. Returns plain values plus `MeshConnector`.
- **`UsbNodeTransport`** over the Android serial plugin, with attach/detach handling and the attach watcher. Line discipline `dtrHighRtsLow`: RTS low, then DTR high, once after open; never touches the lines again; never sets 1200 baud. A continuous reader drains the port whenever it is open.
- **No BLE transport.** USB-only (owner, 2026-10-27): there is no `NusNodeTransport` and no transport choice. If the host port lists no USB devices at all, the transport reports "No USB host" (see the owner decisions at the top).

**`apps/cart_dash`**
- Lighting rework, Messages app, Settings › Devices › Relay box and Accessories, status-bar glyph, Lighting home widget, notification banner, and a `MessageStore` implementation.
- `SourceConfig.relay: off|sim|bridge|live`, wired through dart-defines, settings JSON, the Sources row and `makeBackend`.
- **Create** `android/app/src/main/res/xml/device_filter.xml`. The directory does not exist yet. Entries:
  - `0x303A:0x1001` (vendor 12346, product 4097)
  - `0403:6001` for EXCAR, when that lands
- Add the `USB_DEVICE_ATTACHED` intent-filter to `AndroidManifest.xml`, and the BLE permissions the charger already needs.
- **Do not install the BM2 app on the head unit.** It filters the same 0x303A:0x1001, so Android would offer a chooser on attach, and whichever app opens the port first owns it. Cart Dash shows "Another app has the relay box" when the open fails because the port is busy.

**`DashBackend` / `DashController` / `AppHost`**
- Add `claimAccessoryCommands()`, `claimMeshMessages()` and `claimBoxAdmin()`. Each throws on a second claim.
- Hand `AccessoryCommandPort` only to `builtin.lighting` and its home widget (guarded accessories refuse commands from the widget), `MeshMessagePort` only to `builtin.messages`, and `BoxAdminPort` only to Settings › Devices.

### 4.3 Import fences (`packages/cart_core/test/import_boundary_test.dart`)

- Add `bm2_\w*` to `_driverName`, `_driverPackageUri`, `_driverPath` and `_driverDep`.
- Add `cart_mesh` to `_allowed()`.

`no_command_surface_test` is extended to assert three things:
1. Every console write in `cart_core/lib` goes through `ConsoleGuard`.
2. `DashBackend` has no command methods.
3. The three new ports are each claim-once.

### 4.4 USB plugin choice (resolved; revised 2026-10-28)

- **Our own channel, not a plugin.** Both the relay box (CDC-ACM) and the EXCAR cable (FTDI FT232) go through `cartdash/usb`: `UsbChannel.kt` in the app, with the Dart side in `packages/cart_usb`. It replaced `usb_serial` 0.5.2 and felHR85 UsbSerial 6.1.0.
- **Why (K706, 2026-10-28):** the relay box hung on USB and Cart Dash froze (ANR), then became a process Android could not kill. A thread sat in D state in `usb_start_wait_urb` because felHR85's `USB_TIMEOUT` is 0, so its bulk writes and control transfers wait forever in the kernel; the plugin also ran `setDTR`/`setRTS`/`close` on the Android main thread. Only a finite kernel timeout frees such a thread, so a Dart-side timeout alone could not fix it, and patching felHR85 meant vendoring and rebuilding a large multi-chip library to change one constant and still rewriting the plugin's threading.
- **Rules:** every `bulkTransfer`/`controlTransfer` has a finite timeout (control 0.5 s, each write 1 s); no USB I/O on the main thread (per-port I/O and reader threads, opens and releases on worker threads); the Dart side bounds every call again and closes a port whose call failed or got no answer. The transports bound every port call a third time (3 s) and treat a hung write as the port gone: `UsbNodeTransport` reports the link detached ("Relay box stopped taking data on USB") and the session reconnects with its backoff; the controller link closes and cart_core reports `ctrl.link` lost and reconnects.
- **Line discipline unchanged:** open touches neither DTR nor RTS; the transport sets 115200 8N1, RTS low, then DTR high; CDC refuses 1200 baud on both sides. One claim per box (concurrent opens share one), and the reader drains from the moment the port opens.
- A release build has one USB-serial implementation (this one).

---

## 5. ConsoleGuard (the head unit's equivalent of the charger packet allowlist)

USB carries full `LOCAL_SERIAL` trust, and an authenticated BLE link has the same powers, so the head unit itself must be strict about what it sends on either transport.

**Per-port allowlist**

| Port | Allowed commands |
|---|---|
| Session | line-kill preamble (below), `\r`, `json on`, `log info`, `identity`, `status`, `peers`, `ble`, `control gpio list`, `control gpio read <ROLE>`, `control auth list` (read-only audit) |
| Accessory | `control gpio write <ROLE> 0\|1`<br>`control gpio pulse <ROLE> 1 <50..maxOn>`, only for momentary channels<br>`control send <16hex> write\|pulse <ROLE> …`, only for a mapped `MeshRemoteNode`<br>ROLE and target must be in the bound accessory map |
| Messages | `send <text>`, `dm send <16hex> <text>`, `inbox since <n>`, `inbox read <n>` (never the bare mark-all), `dm status`, `dm receipts`, `dm receipts read on\|off`, `fav` (read-only list), `fav add <16hex> <1-19 chars>`, `fav del <16hex>` |
| Admin (hold-to-confirm) | `control auth list`<br>`control auth add <64hex> <mask>`, where mask is **always explicit** (`ControlCommand.h:414` defaults to `CTRL_CAT_ALL` when it is omitted)<br>`control auth rm\|disable\|enable <id>` |
| Never sent | `reboot`, `ota`, `settings`, `json save`, `netkey`, `inject`, `radiomute`, `txtap`, `wifi`, `toggle`, `ble mode`, `ble pin`, `ble bonds` |

`ble pin` and `ble bonds clear` are USB-only on the box anyway; they belong to the bench, not the head unit.

**Outbound text sanitizer**
- Applies to message text, quick replies and petnames.
- It keeps **printable ASCII 0x20–0x7E only** and caps the result at 120 bytes.
  - CR and LF must go because the console ends a line on CR or LF, so `hi\rcontrol gpio write RELAY_1 1` would run as a second command with full console trust.
  - Non-ASCII must go because receivers turn anything outside 32..126 into `.` (`features/dm/DmSerialCallback.cpp:130-133`). UTF-8 would arrive as dots, so the composer warns instead of sending it.
- The 0x20–0x7E range also removes BS (0x08) and DEL (0x7F), which the console line reader treats as editing keys (`cli/ConsoleLineReader.h`).
- A fuzz test asserts that each guarded write contains exactly one CR, at the end.

**Line-kill before the first command of every session**
- The box keeps one line buffer per channel across a detach or disconnect. A command torn by a detach (for example a 125-byte `send`, which is two USB packets or several BLE writes) stays in that buffer. The `\r` probe at BOOT_WAIT would then **execute the torn fragment**: a truncated message would go out on the mesh, or a stale relay write would run.
- So every open, on either transport, starts with 160 × BS (0x08), which empties any partial line (the longest guarded command, `dm send <16hex> <120 bytes>`, is 144 bytes; BS on an empty buffer does nothing), and only then sends `\r`. This preamble is the one exception to the printable-only rule, and only the Session port may send it.

**Inbound text**
- The firmware already replaces non-printable bytes in `[DM]`/`[BC]` bodies.
- `LineFramer` fires the prompt only on an exact `"> "` at line start.
- Together these mean a message body cannot forge an `[EVT]` line or complete a command early.
- Bodies are still shown as plain text: no link detection, nothing acted on.

---

## 6. Flows

### 6.1 Attach or connect, provision, bind

```
USB: USB_DEVICE_ATTACHED 0x303A:0x1001 (device filter -> permission persists; verify on QF001)
     -> cart_mesh open (dtrHighRtsLow)
BLE: connect to the bonded box id (first time: scan NUS, OS PIN prompt, bond)
 -> MeshConnector -> MeshNodeSession
 -> line-kill preamble, BOOT_WAIT (\r probe) -> PROVISION(cart profile)
 -> BoxBinding.check(identity.nodeId, identity.publicKey fingerprint):
      unbound -> (2026-10-27) if the box declares relay roles (`control gpio list`
                 provisions cleanly): bind it automatically ("Bound automatically" on the
                 status card) and go on; else relay.link=unbound (nothing written).
                 A box the owner forgot is not bound again on its own that session.
      other   -> relay.link=wrong_box (read-only: no writes, no inbox drain);
                 Settings says "A different relay box is attached" with a plain
                 "Use this box" (a tap)
 -> roles from `control gpio list` must cover the accessory map, else relay.link=misconfigured per tile
 -> `ble` must report a PIN set (or BLE off), else red banner "Relay box BLE is open:
      set a PIN over USB on the bench, then pair the head unit"
 -> `control auth list` must match the controllers Cart Dash enrolled, else red banner
      "Unknown remote controller on the box" + hold-to-disable (catches an enrolment made
      over another console)
 -> READY: read each mapped role -> accessory.*; inbox drain; Poller starts.
    No relay is written at READY (section 6.4).
```

The exact `ble` status fields for "PIN set" depend on the PIN work in progress **(verify when it lands)**. As built (2026-10-27) Cart Dash reads the prose `ble` reply: `State: down` or `Mode: off` is off, `Pairing: passkey (set)` is PIN set, anything else advertising is open (BM2's `BleCommand.h` on the board branch).

### 6.2 Tap on a latching accessory

1. `port.set(accessoryId, desired)`. Always absolute; never `toggle`.
2. The gate checks:
   - link is READY and not yielded;
   - the box is bound;
   - the accessory is mapped;
   - the tier allows the caller and the gesture (section 3);
   - at most 4 writes per second per channel.
3. The command runs on the user lane: `control gpio write RELAY_5 1`, followed immediately by `control gpio read RELAY_5` (JSON).
4. The read result is published as `accessory.<id>`. The prose write reply is only checked for "no error".
5. The tile shows **Pending** until the read-back confirms the new state. If nothing confirms within 1 s, it shows "Didn't switch, tap to retry". There is no automatic retry.

Expected time over USB is **about 100–250 ms**. The firmware's CLI task polls its input every 100 ms (`tasks/CliTaskImpl.cpp:118`), and the write and the read are two commands that each wait for the prompt. A poll already in flight can add one more command ahead of them. BLE adds connection-interval latency. The 1 s Pending timeout should still hold **(verify)**.

**If the box reboots mid-command** (between the write and the read, or during the write), the runner gets `PortGone` (USB) or a disconnect (BLE), and the tile goes to Stale rather than "Didn't switch". The box comes back with every relay off (boot parking). The head unit applies the restore rule in section 6.4 and never replays the interrupted tap.

### 6.3 Momentary accessories (horn, beeper)

On press, send `control gpio pulse <ROLE> 1 <maxOn>`, where `maxOn` defaults to 1500 ms. On release, send `control gpio write <ROLE> 0`.

- **A dead head unit cannot hold the horn on:** the box's pulse timer reverts the pin at `maxOn`.
- **Release cancels the timer.** An explicit write cancels any pulse in flight on that pin (`ControlCommand.h:769-771`), so `write 0` on release ends the pulse cleanly and leaves no stale timer.
- **Pulse only from 0.** The console `pulse` reverts to the level it reads before pulsing (`GpioPulse.cpp:42-51`). Boot parking makes that read a defined 0. If the channel reads 1 (a remote left it on), the head unit sends `write 0` first, so the revert target is 0.
- **Pressing again quickly.** Because release cancels the timer, a new press normally finds no armed pulse. If a press does get `PIN_BUSY` (a release that never landed), the head unit sends `write 0` (which cancels the old timer) and then pulses again. It never answers `PIN_BUSY` with `write 1`: a write cancels the timer, so that would remove the dead-man cap.
- The guard never pulses a latching channel.
- **Remote writes bypass the cap.** A remote CTRL `PULSE` on a relay always ends at 0 (`CtrlDirectiveHandler.cpp:387-396`), but a remote `WRITE 1` or `TOGGLE` cancels any pulse and has no cap (`:372-377`). The head unit therefore watches: if a momentary channel reads 1 for longer than `maxOn` with no press of its own in progress, it sends `write 0` and logs "remote". This works only while the head unit is alive; the enrolment rule in section 6.6 is the other half.

### 6.4 Who wins, boot, and restarts

**Nothing turns on at boot.** Relays change state only on an explicit command: a tap on the head unit (USB or BLE), a command from a paired phone on the BLE console, or a mesh directive from an enrolled controller (an empty allowlist means none). Key-on, a box restart and a head-unit restart never switch anything on by default.

| Source | Rule |
|---|---|
| Dash switch (physical) | Wired in parallel on the headlights, so it can always turn them on |
| Box readback | The only truth. The UI never shows "what I last sent" as fact |
| Head unit and mesh CTRL | Last write wins. The head unit **adopts** remote changes and never re-asserts over them, with two exceptions: momentary channels held past `maxOn` (section 6.3), and `lockWhileMoving` channels that a remote turns off while moving (below) |
| Two enrolled handhelds | Last write wins, the same as above; the firmware has no notion of an owner |
| Another app on the head unit (for example the BM2 app) | Cannot share the USB port. Whichever opens first owns it; Cart Dash shows "Another app has the relay box" |
| Head unit on **USB**, a phone connects over BLE (should not happen: the box's BLE console is off since 2026-10-27; kept as a guard) | `[BLE] client connected` appears on the shared output. The head unit **yields**: pauses the command and poll lanes, sets `relay.link=yielded`, shows "Another device has the relay box", keeps draining and handling async lines, and on `[BLE] client disconnected` resumes, re-reads every channel and adopts |
| Head unit on **BLE**, a second central tries | Refused in practice: the box stops advertising once a central connects and restarts only on disconnect (`advertiseOnDisconnect(true)`, `BleConsole.cpp:178`, `:94`), so a second central cannot find it. NimBLE's `CONFIG_BT_NIMBLE_MAX_CONNECTIONS` default is 3 (`NimBLE-Arduino 1.4.3 nimconfig.h:182`, not overridden in BM2), so a central that already knows the address might still connect, and its output would collide **(verify)** |
| A phone holds the BLE console when the head unit wants BLE | The head unit cannot connect; it shows "Another device has the relay box" and retries with backoff |

The real fix for two consoles at once would be per-channel console contexts in BM2 (Appendix A). Until BM2 does that for its own reasons, Cart Dash is the single console client and the phone uses the mesh.

**Polling**
- `control gpio read` for each mapped role, on the poll lane: every 2 s while Lighting or Home is visible, otherwise every 5 s.
- `peers` every 10 s.

**Restore (opt-in per channel, off by default)**
- Each channel has `restore`: `never` (default), `after box restart` (the box came back within 30 s while the head unit stayed up, for example a brownout or a USB re-enumeration), or `after box restart and key-on`.
- With `never`, a channel stays off after any restart. The header offers a one-tap **Restore** of the channels that were on, for as long as the session lasts.
- A restore is an explicit command from the head unit, with a toast such as "Restored: Overhead LEDs". It never restores a momentary channel and never replays an interrupted tap.
- "Key-on" needs no ACC signal: the box is on ACC, so the box appearing after a longer outage (or after the head unit's own start) is key-on.

**Box restart.** Under TinyUSB a chip reset re-enumerates the port; over BLE the link drops. The sequence is:
1. `PortGone` or disconnect, then `relay.link=offline`.
2. Tiles go stale (hatched) and show their last known state.
3. On re-attach or reconnect the box re-provisions. Every relay comes back off (boot parking).
4. The head unit applies the restore rule above.

**Head-unit restart or crash:** the relays hold. On reconnect the head unit adopts the box's state and never replays.

**Key-off.** The whole system's 12 V, the box included, is switched by ACC. Key off means the box is unpowered, every relay coil drops and, with loads on the NO contacts, every load is off. There is no standby drain and nothing to hold while parked. At key-on every relay starts off.

**Head unit asleep with the port open:** the head unit closes the USB port (DTR low) before it sleeps, so the box drops its console output instead of blocking (section 2.2). Over BLE there is nothing to do; the box's ring drops output.

**Driving lockouts on lighting** (`lockWhileMoving`, default on for headlights):
- Turning a `lockWhileMoving` channel **off** locally while moving needs a hold, not a tap. Turning it on is always one tap.
- If a remote controller turns such a channel off while moving, the head unit turns it back on once, and the chip reads "Kept on while driving (remote off)". It does not fight a second remote off; it shows a warning instead.
- "Moving" is defined in section 8. If no speed source is live, the head unit treats the cart as **moving**, which fails safe.
- **Owner decision 2026-10-27:** keep the hold to turn the headlights (low and high beams) off while moving, and with no live speed source the cart counts as moving for this rule, so the hold is required. (Settings › Relay box keeps an override switch, off by default.)

### 6.5 Messages

- **Drain:** on READY, and on each `[DM]`/`[BC]` line, run `inbox since <cursor>`, append to `MessageStore`, and move the cursor to `highWater`.
- **Box restart or key-on:** if `highWater < cursor`, or a restart was detected, reset the cursor to 0.
- **Read state:** `inbox read <rec>` is sent only when the thread is viewed. Read state on the box is shared, which is fine with a single client.
- **Sending:**
  - `dm send <id> <sanitized>` or `send <sanitized>`.
  - States: Queued (key exchange) → Sent → Delivered/Read, from the always-on `[EVT] DM.RECEIPT`.
  - A missing receipt stays "Sent" and is never shown as failed.
  - **While the box is offline or yielded**, Send is disabled with "Relay box offline, not sent", and the draft is kept. v1 has no head-unit outbox, so nothing is sent late or twice after a reconnect.
  - **If the link drops mid-send**, the message state is "Unknown, check before resending", not Failed. The line-kill preamble (section 5) makes sure a torn `send` is never completed on reconnect, but a fully delivered line may already have gone out.
- **Messages while parked:** the box is on ACC, so the cart receives nothing while the key is off. Messages for the owner reach the phone's own node. While the key is on, the box inbox holds the most recent 32 records (`board.cpp:210`); older records are evicted.

### 6.6 Phone control (phase 4, through the mesh)

```
phone BM2 app --BLE--> owner's handheld --CTRL 0x1E (~2.6 s)--> cart box (allowlist, Ed25519, role gate)
  -> head unit sees the change on the next poll -> tile chip "Changed remotely"
     (a poll sees only the new level, so accessory.<id>_src = remote)
```

The box is on ACC, so remote control works only while the key is on.

**Which channels a remote may touch.** The enrolment mask works per category (`CtrlAuthStore.h:85-89`), and all six relays are `CTRL_CAT_RELAY` (`RELAY_5`/`RELAY_6` included, `CtrlAuthStore.cpp:121`). The mask cannot separate a momentary horn from the latching lights. So:
- A controller enrolled for relays can `WRITE` or `TOGGLE` every relay, including the horn, and leave it on.
- The defences are the head-unit `maxOn` watchdog (section 6.3) and the `lockWhileMoving` re-assert (section 6.4). Both need the head unit alive.
- Default: if any mapped channel is momentary, Cart Dash refuses to enrol a controller for the relay category unless the owner overrides it in Settings, accepting the watchdog as the only cap. The owner's choice is Q9.

**Enrolment** is in Settings › Devices › Remote control › Add:
1. Paste the handheld's 64-hex public key.
2. Hold to confirm.
3. Cart Dash sends `control auth add <pk> <mask>` with the mask always explicit, normally `2` (relay).

**"Allow remote control" off** sends `control auth disable` for every entry rather than `rm`, which would reopen the replay window.

---

## 7. Testability before hardware

**`FakeNode` (in `bm2_client/testing`)** is a `NodeTransport` that behaves like a scripted console:
- echo and the `"> "` prompt;
- `json on`, `identity`, `status`, `ble` (BLE off, PIN set, or open), `peers`;
- `control gpio list|read|write|pulse` for `RELAY_1..6`, with the prose reply for write, the `PIN_BUSY` prose line, **a write that cancels an armed pulse**, a console pulse that reverts to the level it read, a remote pulse that always ends at 0, and 8 timers;
- `inbox since|read`, `dm send`, `send`, `control auth *`, `control send`.

It runs behind both a fake USB transport and a fake NUS transport (MTU-sized chunks, notifications split mid-line).

Fault knobs:
- inject `[DM]`, `[BC]`, `[EVT]`, `[BLE] client connected` and `disconnected` lines;
- restart (banner, all outputs 0, inbox cleared);
- torn renders (log lines spliced into replies);
- slow replies;
- detach or disconnect, including **mid-line**: the fake keeps the partial line, as the real `ConsoleLineReader` does, so the line-kill test is meaningful;
- restart between a `write` and its `read`;
- remote (mesh) writes, including a `WRITE 1` that holds a momentary channel on;
- a non-empty `control auth list` containing an unknown key;
- a busy USB port (another app owns it);
- BLE: pairing refused, bond lost, a second central;
- a USB host that stops reading (the fake stalls and then "reboots").

It backs `relay=sim`, the unit tests and the golden screenshots.

**Unit tests:**
- allowlist, plus a sanitizer fuzz test;
- write-not-toggle;
- last-writer adoption;
- **nothing written at READY**, after a box restart or at key-on with every channel at the default `restore: never`;
- opt-in restore: `after box restart` under 30 s and over 30 s, `after box restart and key-on`, and never a momentary channel;
- wrong box, missing roles, BLE-open banner;
- inbox cursor reset;
- momentary cap: release `write 0` cancels the pulse, `PIN_BUSY` → `write 0` + re-pulse (never `write 1`), pulse only from 0, and the remote-hold watchdog;
- driving lockout, for messages and for `lockWhileMoving` channels (local hold-to-off, one re-assert after a remote off, no speed source counts as moving);
- line-kill preamble on both transports: a torn `send` is never completed on reconnect;
- send disabled while offline or yielded, and "Unknown" after a drop mid-send;
- unknown-controller banner;
- enrolment refuses the relay category when a momentary channel is mapped, unless overridden;
- port closed before sleep, and the USB reader keeps draining while yielded;
- BLE-connected yield and resume with re-read;
- BLE reconnect backoff and the bond-lost state;
- transport switch (USB ↔ BLE) tears down and re-provisions, never both at once;
- tier enforcement: guarded accessories refuse Home-widget commands, mini apps get no port;
- import fence;
- claim-once ports.

**Bridge mode:** `tools/bm2_tcp_bridge.py` exposes a real BM2 board on the Mac. Like the EXCAR bridge, it enforces the allowlist rather than redirecting raw bytes. It talks to the board over USB on the Mac; it does not use BM2's TCP console.

**Head-unit de-risk now:** a **Wireless Tracker** (native S3, TinyUSB, 0x303A:0x1001, BM2 bench-proven) on the QF001 or an OTG Android device. Check:
- USB: enumeration; permission persistence; output with DTR high and RTS low; zero boot banners and zero resets over 200 open/close cycles and 50 sleep/wake cycles; hub behaviour; whether QF001 sleep cuts USB power or leaves VBUS on with DTR held; the stall case (hold DTR high, stop reading, inject DMs: does the node keep running or does the watchdog fire?).
- BLE: with BM2's PIN build once it lands, the OS PIN prompt on the QF001, bond persistence across key-off, reconnect time at key-on, a dropped bond, and a concurrent Lester charger link.

**What cannot be proven before the relay board arrives** (all in P3/P4; FakeNode and the Tracker cannot settle them):
- the CH↔GPIO map and the active level;
- whether any channel clicks at power-up, during the 3 s USB wait, or during a flash (the 100k pull-downs and the GPIO45/46 straps);
- how the board's USB VBUS joins its 5 V rail (`board.cpp:20-21` says diode-ORed), and so whether blocking VBUS is required or merely prudent;
- enumeration through the isolator with the box self-powered;
- the re-enumeration rate from motor-controller EMI while driving;
- 5 V rail sag and brownout with all six coils switching at once;
- the module marking (Q2), the TCXO voltage and the 915 MHz link with the hat;
- the HLS8L contact rating at the real loads;
- BLE range and RSSI from the box's mounting place;
- the QF001's USB permission persistence and port count.

---

## 8. UI changes

**Lighting**
- **Layout:** a 2×3 grid of tiles at least 120 px tall, with headlights first. Tiles are accessories, so a `MeshRemoteNode` or `AndroidShortcut` accessory can sit in the same grid.
- **Tile states:**
  - On (filled) and Off (outlined);
  - Pending (spinner, at most 1 s);
  - Didn't switch (amber, tap to retry);
  - Changed remotely (4 s chip; never names the source);
  - Stale (hatched, with age);
  - Unavailable (grey, with a one-line reason);
  - Sent (trigger accessories only, no state).
- **Interaction:**
  - Comfort accessories: a tap.
  - Guarded accessories: hold-to-confirm.
  - `lockWhileMoving` channels (headlights by default) need a hold to turn **off** while moving (section 6.4).
  - Momentary channels are "hold to sound".
- **"All lights off"** (owner, 2026-10-27; replaces the parked-only version and the cancelled "ferry mode"): one action that turns off every mapped light function (`light.*`: running, low and high beams, rope, overhead, underglow; never aux, horn or garage) whenever the box is connected. A tap when parked, a hold when moving or with no live speed (the headlights-off rule). Nothing stays locked: each light can be turned on again as usual, and nothing is dimmed or published beyond the lights' own keys. It sits in Lighting's header and as a Control Center tile (shown while the relay box source is on), and is one action (`DashController.lightsOff`, hold id `lights.all_off`) so a physical button can be mapped to it later.
  - **The dash switch.** The headlights are the cart's own (its hand control and factory relays; Q3 revised 2026-10-27), so Cart Dash cannot turn them off. If the ILL input (`body.lights`) still reads on a second after the relays are off, All lights off says "Turn the dash headlight switch off too" (Lighting header, the tile, a notice).
- **"Restore"** appears after a restart while any channel that was on is off (section 6.4).
- **Box offline or yielded:** every tile goes Stale and the header reads "Relay box not connected" (or "No USB host") or "Another device has the relay box".
- **Low beams:** a read-only tile from ILL (section 3, "Sensed and switched lights").
- **Theme and caption:** `body.lights` is the ILL input only (2026-10-27: no relay fallback; the dash does not switch the headlights).
- **Copy (owner, 2026-10-27):** minimal throughout. The relay status card says "Connected" with the node id as a detail; nothing about binding in the normal case; a different box gets "Different relay box · Use this box".
- **Home widget:** a Lighting widget (2–3 favourite comfort toggles plus a box status dot), which `home-widgets-design.md` deferred until real control existed. Guarded accessories do not appear on it.

**Messages (new, `builtin.messages`)**
- **Superseded 2026-10-27** by `2026-10-27-messages-app.md` (the design of record for the app). The owner's answers removed the driving rules this section used to carry: no keyboard lock and no moving definition for Messages, message text always shown (banner and widget included), quick replies are ordinary chips, and no auto-reply. "Tap to hear" stays as an extra action.
- Still true here: conversations are a Broadcast channel plus one per DM peer, named by petname; 120-byte printable-ASCII text (section 5); a shell-level banner fed by `MeshService` (DM: chime and banner; broadcast: badge; at most one banner every 5 s).

**Settings › Devices › Relay box**
- **Status card:**
  - link (with the transport's own reason when it is down, e.g. "No USB host"), node ID and key fingerprint;
  - BLE console as a read-only fact: off (expected, grey), on with a PIN (warn: should be off), open without a PIN (red);
  - detach, timeout and box-restart counters since key-on.
- No transport selector and no BLE pairing (USB-only, 2026-10-27).
- **Bind / Forget** (owner, 2026-10-27: "why is hold to bind a thing if it's connected to USB ... it's connected, that's enough"): no hold and no binding talk. The first box that attaches over USB and provisions cleanly is taken into use on its own; the status card just says "Connected". A different box later gets "Different relay box" and a plain **Use this box** (a tap). **Forget** is a tap and a confirm; the forgotten box is not bound again on its own that session. The identity check against the bound box (node id plus the whole public key) stays.
- **Accessory map:** accessory id, label, icon, provider (relay channel `RELAY_1..6`, remote node, Android shortcut), kind (latching, momentary with `maxOn`, trigger), tier (comfort or guarded), polarity (active-high or active-low), `lockWhileMoving`, `restore` (never, after box restart, after box restart and key-on; default never), show on home.
- **Click test:** a 300 ms pulse, parked only.
- **Remote control:**
  - master switch;
  - enrolled controllers from `control auth list`, with any entry Cart Dash did not enrol flagged red;
  - add, disable and remove;
  - refusal counters.
- **Diagnostics:** a read-only console log and "Re-provision".

**Rail (2026-10-27):** Lighting sits on the rail once a relay box is bound, in the Apps grid otherwise.

**Data sources:** a new row, "Relay box: Off / Sim / Live" (no bridge yet).

**Telltales and the cart (2026-10-27):** the status bar shows a light function's telltale only while it is bound, fresh and on (running lights and low beams green, high beams blue; the ILL headlight icon gives way to the low-beam relay), and steps aside while Lighting is open. The stage cart draws each function from its key.

**Status bar glyph** (only when a box is bound): green = READY (small USB or BLE mark); amber = reconnecting or yielded; red = absent for more than 10 s, wrong box, misconfigured, or BLE open without a PIN.

---

## 9. Install, power and security notes

**Power**
- The box and every relay load are on **fused ACC-switched 12 V**. Key off means the box is unpowered and every load is off, physically. Cart Dash does not depend on app logic for key-off.
- **Install rule: wire every load to the relay's NO contact, never NC.** A non-latching relay's coil drops whenever the box is unpowered, rebooting or being flashed; NO is open then, so the load is off. A load on NC would be ON whenever the box is unpowered. **The one exception (2026-10-27): the running lights**, which must fail on as they do today: wire them through NC and mark the channel inverted (section 3).
- The head unit's own ACC wiring is not a design input any more; nothing in the restore rule uses it.

**USB path** (only if the USB transport is used)
- Use a full-speed isolator (ADuM3160 class; the ESP32-S3 is 12 Mbps), or at minimum a VBUS-break adapter plus a star ground.
- **Check the isolator's downstream VBUS.** Many ADuM3160 modules have an on-board isolated DC-DC that *outputs* 5 V on the device side. Connected to a self-powered box, that output fights the box's XL1509 5 V rail. Cut or jumper that output so that nothing drives the box's VBUS pin.
- **Back-power in the other direction.** BM2's board notes say USB 5 V is diode-ORed into the rail (`board.cpp:20-21`) **(verify)**. Blocking VBUS covers both directions anyway.
- Keep the cable short and shielded with ferrites, strain-relieved, away from motor and controller leads.
- USB noise shows up as **re-enumerations**, not garbled bytes, so reconnect handling is a core path. Settings suggests an isolator, or BLE, after more than 3 detaches in 10 minutes.

**BLE path**
- On the bench, over USB: `ble pin <6 digits>` (pick one per box, not a shared fleet PIN). Then pair the head unit once in the cart. Do not pair phones you do not need.
- Pair in a quiet place: a recorded pairing exchange can be brute-forced offline.
- Mount the box so the head unit has a clear path; check RSSI at install.

**Relays**
- HLS8L contacts are about 10 A at 30 VDC **(verify)**.
- Fuse each branch.
- Headlights, light bars and loads above 5 A go through an automotive 30/40 A relay driven by the board relay (its coil on the board relay's NO contact).
- CH5/CH6 sit on the GPIO45/46 strap pins. BM2 notes the relay network only pulls them down, which is the normal boot value (`variant.h`); the P3 click test confirms no chirp at power-up before a horn goes there.
- Reflash or work on the box with the key off and a bench supply, so the loads are unpowered. During a flash or the ROM bootloader, no firmware is holding the pins.

**Threat summary**

| Threat | Control |
|---|---|
| Strangers over BLE | BM2's static-PIN LESC bond (in progress): no advertising until a PIN is set, no console bytes without the bond. Cart Dash alarms if BLE is open without a PIN |
| A sniffed BLE pairing brute-forced offline | Pair once, in a quiet place; per-box PIN; `ble bonds clear` + new PIN over USB if in doubt |
| A controller enrolled over another console (BLE before the PIN, or TCP) | Every READY audits `control auth list` against Cart Dash's own record (section 6.1); Cart Dash never sends `wifi` |
| Forged mesh CTRL | Firmware crypto, plus an explicit category mask at enrolment |
| A genuine remote holding the horn on, or switching headlights off while driving | Enrolment refused for the relay category when a momentary channel is mapped (unless overridden); head-unit `maxOn` watchdog and `lockWhileMoving` re-assert (sections 6.3, 6.4, 6.6) |
| A torn command completed on reconnect | Line-kill preamble on both transports (section 5) |
| Command injection through text | `ConsoleGuard` |
| Rogue USB board, or a stranger's BM2 box | Pinned binding; a wrong box is read-only |
| Other APKs and mini-apps | No ports, no message bodies, read scopes only (section 3) |

Port 9876 (wireless ADB) is already a release blocker in the main design.

---

## 10. Disagreements and how they were resolved

| # | Topic | D1 / D2 / D3 | Resolution and evidence |
|---|---|---|---|
| 1 | CH5/CH6 roles | `EXT_0/1` / `RELAY_5/6` / `RELAY_5/6` | **`RELAY_5/RELAY_6`.** BM2's board port added them (0x14/0x15, `GpioRole.h`, `90e7f9c`) with no wire change, and guarded the old mask alias (`GpioRoleRegistry::updateMask` gives index > 3 no bit). The `EXT_0/1` workaround is retired. |
| 2 | JSON for write/pulse | not needed / must / needed | **Not needed.** Confirm with `control gpio read`, which is already JSON (`ControlCommand.h:728-746`). No BM2 change. |
| 3 | Change events | rely on `CONTROL.ACTUATE` / always-on must / always-on must | **Poll, and say only "Changed remotely".** `ACTUATE` is debug- and instrumentation-gated (`TestEvents.h:33-57`) and mesh-only (`CtrlDirectiveHandler.cpp:347`). No BM2 change. |
| 4 | Reboot detection | `PortGone` / `bootCount` must / `PortGone` + banner + uptime | **`PortGone` or BLE disconnect, plus inbox `highWater` drop.** `status` has no bootCount, uptime or resetReason (`StatusCommand.h`); not requested. |
| 5 | Restore after a box restart | head-unit prompt / firmware `restoreLast` / head-unit policy | **Head unit, opt-in per channel, default restores nothing** (2026-10-24 owner decision: nothing turns on at boot). The box boots all-off (`parkRelaysDeenergized`, `AppInit.cpp:1077`). One-tap Restore is offered. |
| 6 | Horn dead-man | — / pulse retrigger / pulse | **Capped pulse, `write 0` on release.** Since `74f92b6` a write cancels an armed pulse (`ControlCommand.h:769-771`), so release ends it cleanly and the `PIN_BUSY` fallback is `write 0` + re-pulse, never `write 1`. Remote pulses on relays end at 0 (`CtrlDirectiveHandler.cpp:387-396`). It does not cover a remote `WRITE 1` (sections 6.3, 6.6). |
| 7 | USB mode | MODE=0 + DTR high / same + `enableReboot(false)` / MODE=0 + DTR high | **MODE=0 as BM2's env ships it; DTR high once, RTS never raised, never 1200 baud.** BM2 does not call `enableReboot(false)`, so the reset hooks are live (`USBCDC.cpp:193-233`, `:257`); the line discipline avoids both. The blocking write (`USBCDC.cpp:388-410`) is handled on the head unit (always drain, close before sleep) and as a failure mode; BLE avoids it. |
| 8 | USB plugin | reuse `bm2_usb` / reuse `bm2_usb` / own transport | **Own `cartdash/usb` channel** (2026-10-28, section 4.4): `UsbChannel.kt` + `packages/cart_usb`, shared with the EXCAR cable. Replaced `usb_serial`/felHR85, whose unbounded USB transfers froze the K706. |
| 9 | Provision log level | debug / info / info | **`log info`** through `ProvisionProfile`. |
| 10 | BLE in v1 | off; fallback in P4; auto-yield / off until auth + contexts / off until auth + contexts | **On, as an alternative to USB** (2026-10-24): BM2's static-PIN bond is the auth. One console client at a time; the head unit yields to another BLE central when on USB, and a second central cannot find the box when the head unit holds BLE. Per-channel contexts stay a BM2 option (Appendix A). NUS on `flutter_reactive_ble`. |
| 11 | Binding | nodeId / nodeId / nodeId + key fingerprint | **nodeId + public-key fingerprint.** `identity` emits both (`IdentityCommand.h:42-43`). |
| 12 | Text safety | none / sanitizer / sanitizer + fuzz | **Sanitizer + fuzz, narrowed to printable ASCII**, because receivers turn non-ASCII into `.` (`DmSerialCallback.cpp:133`). |
| 13 | Key-off | app key-off policy / keyed feed / loads on ACC 12 V | **Box and loads on ACC 12 V, loads on NO contacts** (2026-10-24). |
| 14 | Typing while moving | owner's call / off above 3 mph / off above 2 mph for 2 s + TTS | **D3 default**, tunable; owner question Q4. Superseded 2026-10-27: no lockout for Messages (Q4 closed). |
| 15 | Enrolment mask | relay + EXT noted / — / relay only | **Always explicit.** All six relays are one category (`CtrlAuthStore.cpp:121`), so the mask cannot exclude the horn; enrolment for relays is refused while a momentary channel is mapped unless the owner overrides. The firmware defaults to `CTRL_CAT_ALL` if no mask is given (`ControlCommand.h:414`). |
| 16 | Device filter | "next to the FTDI entry" / — / new filter | **Create `res/xml/device_filter.xml`.** `apps/cart_dash/android/app/src/main/res` has no `xml/` directory yet. |
| 17 | Polling cadence and `maxAge` | 2 s / 10 s / 3× poll / event-driven, no `maxAge` / 5 s, 15 s | **2 s visible / 5 s background, `maxAge` 15 s.** No event-driven mode, since BM2 emits no change events. |

---

## 11. Phased plan

| Phase | Work | Hardware | Exit test |
|---|---|---|---|
| **P0** Console client | `cart-dash/packages/bm2_client` ported from the BM2 app (+ `ProvisionProfile`, `FakeNode`, parity fixtures) | none | Parity fixtures green; `FakeNode` passes the framer and runner fixtures with random re-chunking (USB-sized and BLE-sized) |
| **P1** Cart Dash in sim | Bus keys and scopes; `AccessoryService`, providers, `ConsoleGuard`, `BoxBinding`, `MeshService`; three ports; `cart_mesh` with USB and NUS transports; Lighting, Messages, Settings › Devices; fence tests; `relay=sim` over `FakeNode` | none | All unit tests in section 7; goldens of every tile state at 1280×720 |
| **P1b** Real node, no relays | `tools/bm2_tcp_bridge.py`; Wireless Tracker on the QF001 (or OTG Android) over USB, and over BLE once BM2's PIN build lands | an existing BM2 board | End-to-end messaging with a handheld; DTR-high output; zero resets over 200 opens and 50 sleep/wake cycles; detach and re-attach work; a torn `send` is not completed on reconnect on either transport; the USB stall case recorded; QF001 sleep behaviour on USB recorded; BLE pairing prompt, bond persistence, reconnect at key-on, and a concurrent charger link |
| **P2** BM2 build as shipped | Flash the board-branch build (and the PIN build when it lands) on a Tracker with `RELAY_1..4` mapped to LEDs, or on the relay board if it has arrived. No firmware work for Cart Dash | Tracker | Relays low at boot; write cancels an armed pulse; BLE silent until `ble pin`; an unbonded central gets no console bytes |
| **P3** Boards on the bench | Flash; meter the CH↔GPIO map and active level; CH5/6 at power-up; module marking; TCXO 1.8 V vs 1.7 V and the 915 MHz link; current with all six coils on; enumeration with VBUS blocked; with and without the isolator (downstream VBUS cut); how USB VBUS joins the 5 V rail; channel clicks during a flash; LoRa TX next to the USB cable; BLE pairing with the PIN | relay board + hat | P1b tests repeated on this board; no back-feed; zero resets; no click at power-up on CH1–CH6 (or CH5/6 reserved for non-critical loads) |
| **P4** Cart install + mesh messaging | Fused ACC 12 V branches, loads on NO, parallel headlights, isolator if USB, routing; port count (hub if needed) or BLE RSSI; no mesh controller enrolled | cart | Under 1 detach or disconnect per hour while driving; every load off at key-off and still off at key-on; `control auth list` empty, so a mesh CTRL directive from a handheld changes nothing; messages to and from a handheld while driving |
| **P5** Optional | `MeshRemoteNode` garage door; `AndroidShortcut` accessories; more rule inputs (a lux sensor, high beams sensed on the box) if the owner wants them (Q12) | — | — |

---

## 12. Open questions and decisions for the owner

Closed in the 2026-10-24 revision: box power (ACC), the ACC source for the restore rule (box powered = key on), the BLE PIN (static PIN pairing), and firmware ownership (BM2 is BM2; nothing is asked of it). The list is renumbered.

1. **Free USB-A ports: closed (2026-10-24).** A USB hub is acceptable if the QF001 runs out of ports once ZLink, DVR and EXCAR are connected; the box can still use BLE instead.
2. **Module marking.** BM2's board leg assumes the WROOM-1U-N16 with no PSRAM (`board.cpp:45-47`). If the can says N*R8 (octal PSRAM), GPIO35–37 are used internally and clash with the hat's SPI.
3. **Headlights: revised 2026-10-27.** The dash does not switch the headlights: the cart's hand control and factory relays stay in charge. The low beams are sensed through the head unit's ILL input on the headlight feed; high beams are not sensed for now (a relay-box input may come later).
4. **Driving lockout: closed (2026-10-27).** Messages: none. Typing and message text work the same parked or moving, text preview is always on, no auto-reply (`2026-10-27-messages-app.md` section 13). Headlights: the hold to turn them off while moving stays, and unknown speed counts as moving. The question was: Is "over 2 mph for 2 s" right? Text preview off by default? Is auto-reply wanted? With no live speed source, should the cart count as moving?
5. **Strip type: closed (2026-10-24).** Plain on/off on one relay channel; no controller, no colour.
6. **Phone path: closed (2026-10-24; revised 2026-10-27).** Relays are driven from Cart Dash over USB only. The box's BLE console is off, so no phone connects to it directly; phone control of relays, if it is ever wanted, goes through the mesh (an enrolled controller, Q9). The mesh is for messaging, not everyday control.
7. **App-level owner PIN.** BLE access is now settled by the box PIN. Is a separate Cart Dash PIN wanted for bind, enrolment and other admin actions on the head unit, or is physical cart access enough?
8. **Sign-off.** Accessory control would be the first command surface outside the charger, through new claim-once ports.
9. **Which channels may a remote touch? Default closed (2026-10-24): none.** The owner does not enrol any mesh controller in v1, so the box ignores every mesh CTRL directive (empty allowlist). The rest of this item applies only if the owner later authorizes a controller (a "master"): all six relays are one category, so enrolling a controller for relays lets it switch the horn too. Options: no remote relay control while a horn is mapped (default); allow it and rely on the head-unit `maxOn` watchdog; or keep the horn off the box. Should headlights be excluded from remote control entirely (only possible by not enrolling the relay category)? CH5/CH6 are the strap pins, so a horn there waits for P3's click test.
10. **Reflash access.** BM2 leaves the USB auto-reset on, so a laptop on the box's USB-C can reflash it, with BOOT+RESET as the fallback. Should the enclosure expose the USB-C and the buttons, or are firmware updates OTA-only once installed?
11. **Messages while the box is offline: closed (2026-10-27).** No outbox: Send stays disabled offline and the draft is kept. The question was: The design disables Send and keeps the draft. Is a head-unit outbox that sends on reconnect wanted, accepting late delivery?
12. **Automations: per-light rules (2026-10-27).** Owned by the Lighting app (section 3, "Automations"), in Cart Dash, issuing ordinary commands over the same USB session, never in BM2. Switched lights only: On when Key on / Headlights on / Dark, Off when Charging / Headlights off; running lights default On with the key, Off while charging. No headlight automation (the cart's hand control switches them).

---

## 13. Failure modes

| Failure | What happens | Handling | Where tested |
|---|---|---|---|
| Box offline (unplugged, fuse, re-enumeration storm, BLE out of range) | `PortGone` or disconnect, `relay.link=offline` | Tiles Stale with age; dash switch still works for headlights; Send disabled; status glyph red after 10 s; an isolator or BLE is suggested after more than 3 detaches in 10 minutes | FakeNode detach; P4 detach rate |
| Box restarts mid-command | The write may or may not have applied; the box comes back all-off (boot parking) | The tile goes Stale, not "Didn't switch"; opt-in restore only; the tap is never replayed (section 6.2) | FakeNode restart between write and read |
| Torn line on detach or disconnect | The partial line stays in the box's line buffer | Line-kill preamble before the first `\r` (section 5); a send in flight shows "Unknown" | FakeNode mid-line detach on both transports; P1b |
| Head unit freezes with the USB port open (key on; sleeping with the box powered cannot happen, both are on ACC) | The box console spins in `USBCDC::write`, pulses stop reverting, and the watchdog reboots the box within about 5 s; every relay drops to off | USB reader always drains; port closed before sleep; on reconnect the head unit offers Restore. A head unit prone to freezing should use BLE | P1b stall test |
| Head unit crashes | Relays hold; a horn pulse reverts at `maxOn` | Adopt the box state on reconnect | Unit test: adoption |
| Two controllers (head unit + mesh, or two handhelds) | Last write wins | Adopt, except for the momentary `maxOn` watchdog and the `lockWhileMoving` re-assert | Unit tests (section 7) |
| Remote holds a momentary channel on | Mesh `WRITE 1` has no cap and cancels any pulse | Enrolment refused for relays while a momentary channel is mapped (unless overridden); head-unit watchdog | FakeNode remote write |
| Another app owns the USB port | Open fails as busy | "Another app has the relay box"; do not install the BM2 app on the head unit | FakeNode busy port |
| Console exclusivity: phone on BLE while head unit on USB | Shared output and shared `json`/`log` state collide | Yield on `[BLE] client connected`, keep draining, resume and re-read on disconnect | FakeNode injected lines |
| Console exclusivity: second BLE central while head unit on BLE | Box is not advertising; a central with the address might still connect (NimBLE allows 3) | Treated as a collision: if `[BLE] client connected` appears while the head unit holds BLE, the session pauses and re-provisions **(verify)** | P2 with two centrals |
| BLE pairing lost | Encryption fails or the link drops at once | "Pairing lost" state; stop retrying; owner re-pairs | FakeNode bond lost; P1b |
| BLE open without a PIN (old build, or PIN cleared) | Anyone in range gets the full console | Red banner; set the PIN over USB on the bench; `control auth list` audit on every READY | P2; unit test: unknown controller |
| USB back-power | Head-unit VBUS feeds the coils, or the box 5 V feeds the head unit | VBUS blocked, the isolator's downstream VBUS cut, and the board's VBUS path checked | P3 |
| Ground loop and EMI | Re-enumerations rather than garbled bytes | Isolator, star ground, short shielded cable; reconnect is a core path; or BLE | P3 (LoRa TX next to the cable), P4 |
| USB line handling resets the box | 1200 baud or the DTR/RTS dance reboots into the ROM loader | `dtrHighRtsLow` discipline; never 1200 baud | P1b 200-open test |
| Relay state at boot | Pins float until `parkRelaysDeenergized` runs (after the up-to-3 s USB wait); GPIO45/46 are straps; flashing leaves pins undriven | 100k pull-downs hold coils off; loads on NO; flash with the key off; CH5/CH6 only after the click test | P3 scope and click test |
| A load wired to NC | It is on whenever the box is off | Install rule: NO only; P4 checks every load is off at key-off | P4 |
| Driving safety | Switching headlights off while moving | Headlight hold-to-off and remote re-assert; no speed source counts as moving (Messages has no lockout, owner 2026-10-27) | Unit tests: driving lockout |
| Readback says on but the load is dead | GPIO level is not contact or load state | ILL load sense on headlights; otherwise documented as a limit | P3 |

---

## 14. Implementation status (2026-10-27)

Built on `feature/relay-box` (P0 and the relay half of P1); everything is sim- and FakeNode-tested, nothing has run against the board from Cart Dash yet.

**Built**
- `packages/bm2_client`: the port of BM2's console client (commit `c63d0f1`), `ProvisionProfile`, the open-preamble hook for the line-kill, and `FakeNode`. BM2's own framer, classifier, parser, runner, session and transport tests run as parity tests over its real-node transcripts.
- `vehicle_bus`: `accessory.<id>` and `accessory.<id>_src` for the catalog, `relay.link`, `relay.transport`, `mesh.*`; scopes `vehicle.accessory.read` and `mesh.summary.read`.
- `cart_core`: `ConsoleGuard`, `BoxBinding`, `MeshNodeSession`, `AccessoryService` (with the restore, watchdog and lockout rules), `MeshService` and the `MessageStore` interface, `AccessoryMap`, `MotionRule`, the three claim-once ports, `SourceConfig.relay`. Import fence and leak walker cover `bm2_*`.
- `cart_mesh`: `UsbNodeTransport` (`dtrHighRtsLow`, always draining) and `usbMeshConnector`.
- App: Lighting's accessory grid and Home widget, Settings › Relay box, the Data sources row, the status-bar glyph, relay notices, `device_filter.xml` with 303A:1001.
- Light functions (2026-10-27): the extended catalog, `AccessoryCatalog`, status-bar telltales and the stage cart's lights, all from the readback keys.
- Messages contract (2026-10-27): `MeshService` with epochs, gap rows, re-drain dedup, Sending/Queued/Sent/Delivered/Read/Unknown/Not sent, FIFO pending flush, held early receipts, per-record read sync, petnames with `fav` mirror and import, receipt policy; `mesh.unread_broadcast`.

**Differences from the text above**
- `vehicle.accessory.read` also grants `relay.transport` (built-ins need some scope to read it; it only says `usb` or `none`).
- `relay.link` never takes `sim` or `bridge`: the link states are the same in sim, and the signal quality says it is simulated. There is no bridge mode yet (`tools/bm2_tcp_bridge.py` is not written).
- "Settings › Devices" does not exist in the app; the page is a top-level Settings entry, "Relay box", shown while the relay box source is on or a box is bound.
- Hold times: 0.8 s on a Lighting tile (guarded, and lock-while-moving off while moving), 1.5 s for bind, forget and disabling a controller.
- The click test is an admin command (`control gpio pulse <ROLE> 1 300`, parked only) and so may pulse a latching channel; the accessory port still never pulses one.
- `MeshRemoteNode` and `AndroidShortcut` are in the map model but not wired (P5), so no tile shows "Sent" yet.
- Enrolling a controller has guard support (`control auth add` with an explicit mask) but no UI, per Q9's default (none in v1). Unknown controllers are flagged and can be disabled by hold.
- The status card has no firmware version: `status` does not report one in JSON.
- The default map keeps the horn off the GPIO45/46 strap pins (CH5/CH6) until the P3 power-up click test: CH1 low beams, CH2 high beams, CH3 running lights, CH4 horn, CH5 rope lights, CH6 overhead LEDs.
- Low and high beams default to the comfort tier (a tap turns them on) with `lockWhileMoving`, not "guarded": the owner's own words were "turn it on (tap)", and guarded would make turning them on a hold too. A beam is still a hold to turn off while moving, and stays off the Home widget.
- Messages (the contract in `2026-10-27-messages-app.md` §8): a detach alone does **not** start a new inbox epoch. Native USB re-enumerates on a cable glitch while the box keeps its inbox and record numbers, so bumping the epoch on `PortGone` would re-drain old records under a new epoch, and the 2-minute dedup would not catch records older than that. A new epoch starts only when the box reports `highWater` below the cursor. (Pushed back to the Messages spec's §8.3, which also lists `PortGone`.)
- The Messages port's `link` has no `pairing_lost` (USB-only), and reports `sim` for a ready simulated box.
- `LineFramer` in `bm2_client` takes a 16 KiB line limit for Cart Dash: a full `inbox since 0` reply is one JSON line of up to 32 records (~10 KiB), which BM2's 1 KiB guard would tear.

**New (verify)**
- The `cartdash/usb` channel touches neither DTR nor RTS on open, and close only releases the interface (the box sees DTR drop). Nothing passes through DTR low with RTS high, the first step of the arduino-esp32 reset dance, so neither should reset the box **(verify on the QF001: zero resets over 200 open/close cycles, P1b)**.

**Deferred**
- The Messages app UI, `SqliteMessageStore` and `MessageAlerts` (the Messages spec's MA1-MA5): `MeshService`, the `MessageStore`/`MessageView` interfaces and the port follow that spec's §8.5; the app uses an in-memory store until the SQLite one lands. The key-exchange strip (§4.2) is not fed yet.
- (Removed, not deferred: the BLE transport. USB-only, owner 2026-10-27.)
- `tools/bm2_tcp_bridge.py` (bridge mode), automations beyond the per-light rules (Q12), closing the USB port before head-unit sleep (the transport closes with the session; no sleep hook yet).

---

## Appendix A. Possible BM2 improvements (BM2's own call, not required by Cart Dash)

Nothing in this design depends on any of these. They are listed because they would also be genuine BM2 improvements; if BM2 adopts one, Cart Dash may simplify.

- **Non-blocking USB console output.** Write only what `Serial.availableForWrite()` says fits and count drops, as the BLE ring already does. Removes the "host stops reading" stall for every native-USB board.
- **`Serial.enableReboot(false)` on deployed relay boards**, with BOOT+RESET or OTA for updates.
- **Per-channel console contexts.** Separate `json`/`log` state and reply routing per channel, so USB and BLE could both be command clients.
- **Always-on GPIO change events with a source** (`usb|ble|mesh:<id>|pulse_end|boot`), which would let tiles drop polling and name who changed a pin.
- **JSON replies for `control gpio write|toggle|pulse`**, and a one-line `control gpio state`.
- **`bootCount`, `resetReason` and `uptimeS` in `status`**, for brownout diagnosis.
- **Per-role remote policy** (`remoteWritable`, firmware `maxOnMs`), so a remote cannot hold a momentary relay on.
- **Docs:** `docs/serial-api.md:41` says the max line is 127 characters; the code says 576.
- **Extracting the app's console code into packages** (`bm2_console`, `bm2_usb`), which Cart Dash would then use instead of its port.
- **An RS485 bridge** on the board's isolated UART (GPIO17/18, reserved with no driver today), which could one day carry the EXCAR link and free a USB port.
