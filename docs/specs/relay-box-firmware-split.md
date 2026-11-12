# Relay box firmware split: one chip, two jobs?

**Status:** DRAFT 2026-10-24. It answers the owner's question below and needs one decision (§6).
It extends `relay-box-and-mesh-integration.md` and changes nothing in that document unless the owner picks option C.

## 0. The question

> Could the ESP32-S3 on the Waveshare relay board run a minimal BattleMesh node on one core, doing
> messaging only (maybe BLE to the cart)? The other core would run a separate, non-BM2 program
> that talks to Cart Dash over USB for relays, lights and a light sensor. The point is a cleaner
> split than "BM2 does everything".

**Short answer.** The split is a good idea, but cores are the wrong place to draw it. On this chip
the two cores share one memory, one image, one USB port and one set of pins, so a "BM2 core" and
a "cart core" are still one program. That gives you the coupling of one firmware without the
isolation of two. The split you're after comes from one of two things:

- **A: a boundary in policy** (one board, BattleMesh as it is). This works today.
- **C: a boundary in hardware** (two boards, two firmwares). This gives a fully independent
  cart I/O program.

Option B, two programs on two cores, is analysed in §3 and not recommended.

## 1. What the chip actually gives you

All facts are from the relay branch (PR #46) and the toolchain on this machine. None is bench-verified.

- **BattleMesh already uses the two cores this way:**
  - Core 1: `RadioTask` (priority 5) and `NodeTask` (priority 3, 100 ms tick). This is
    `main.cpp`, and `docs/architecture.md` says it is deliberate, to keep radio timing clean.
  - Core 0: the console task (where USB/BLE `control gpio` commands run), the BLE stack and
    WiFi/TCP.
  - So "the mesh on a core of its own" is already true.
- **One memory, one crash domain.** Both cores see all RAM and nothing protects one task's memory
  from another's. A crash on either core resets the chip.
  - For the cart that is acceptable: the reboot drops every relay (NO contacts, parked LOW at
    boot), and the headlights also have the factory switch.
- **One USB serial port.** The relay env uses the S3's native USB through TinyUSB. The prebuilt
  Arduino-ESP32 2.0.17 library sets `CFG_TUD_CDC` from `CONFIG_TINYUSB_CDC_ENABLED`, which is 1
  (`tools/sdk/esp32s3/*/include/sdkconfig.h`). The Arduino `USBCDC` wrapper allows two
  instances, but the compiled stack exposes one.
  - A second serial port means rebuilding the Arduino-ESP32 libraries, or using a USB vendor
    interface, which Android can open through its USB host API but which is not a serial port.
    Neither has been tried.
- **No resource pressure.**
  - Usage: about 108 KB of 512 KB SRAM and 1.45 of 16 MB flash.
  - LoRa airtime is the mesh's limit, not CPU.
  - A smaller node frees nothing useful.

## 2. Option A: one board, BattleMesh as it is (current plan, built)

BattleMesh runs the radio, the mesh and the relays. Cart Dash owns every meaning
(`relay-box-and-mesh-integration.md` §3).

- **The mesh is messaging-only by policy:**
  - No controller is enrolled, so every remote CTRL 0x1E directive is refused.
  - The relay board never becomes time authority (`neverRoot`, PR #46).
  - The mesh carries messages and nothing else.
- **Relays:** `control gpio write/toggle/pulse/read` over USB, or BLE with a PIN.
- **Light sensor today:**
  - **Digital threshold works now:** a module with a digital output (comparator with a threshold
    pot) on a free header pin, declared as an `INPUT_n` role, read by Cart Dash with
    `control gpio read`.
  - **Declaring the pin:** this needs a board-leg change, only after the pin has been
    continuity-checked on a unit.
  - **Candidate pins:** ADC1 pins 5, 8, 9 and 10. ADC2 is off-limits because WiFi owns it.
- **Light sensor, analog lux reading: not available today.**
  - The `ADC_0..3` roles exist, but `control gpio read` calls `digitalRead`.
  - An analog read, or an I2C lux sensor such as VEML7700 or BH1750, would be new BattleMesh work.
    Whether to build it is BattleMesh's call (Appendix A).
- **Cost:** none, it's built.
- **Limit:** the box can only do what BattleMesh's generic GPIO offers. Anything richer means
  asking BattleMesh for a feature.

## 3. Option B: two programs on one chip (the question as asked), not recommended

Shape: BattleMesh is cut down to messaging on core 1. A cart I/O program on core 0 owns the
relays and sensors and has its own USB link to Cart Dash.

| Problem | Why it bites |
|---|---|
| One image | Both programs must be compiled and flashed together. Either BattleMesh becomes a library with an app slot (a BattleMesh change, against "BM2 is BM2"), or the cart repo builds BattleMesh's sources under its own `main.cpp`, which is a fork to re-merge on every BattleMesh update. |
| One USB serial port (§1) | BattleMesh's console owns it today. The relay board's PIN can **only** be set over USB serial (`ble pin`), so if the cart program takes USB, the board can never advertise BLE. Sharing the port needs a protocol mux or a rebuilt TinyUSB. |
| Pin ownership | The BattleMesh board leg claims GPIO 1, 2, 41, 42, 45 and 46 as `RELAY_1..6` and parks them at boot. Two owners of one pin is the race PR #46 fixes, rebuilt at a larger scale. |
| Core 0 is not free | BattleMesh's console, BLE stack and WiFi already run there. "Cart core" really means "cart tasks among BattleMesh's tasks". |
| No isolation | A bug in either program can corrupt the other's memory, and either one's crash reboots both (§1). |

B costs the most and isolates the least. The cleanliness it promises is better had from A
(policy) or C (hardware).

## 4. Option C: two boards, two firmwares (the clean split)

- **Relay board runs "cart I/O":** a small single-purpose firmware owned by the cart-dash repo,
  not BattleMesh.
  - It handles relays, a light sensor (analog or I2C, whatever is wanted) and later anything
    else: PWM dimming, inputs, interlocks, maximum on-time.
  - It talks to Cart Dash on its single USB serial port with a tiny line protocol, which Cart
    Dash already knows how to speak through `usb_serial`.
  - It has no radio, no BLE, nothing to pair, and it starts with everything off.
- **A separate BattleMesh node handles messaging.** That means an existing supported board,
  e.g. `heltec_v3`, running stock BattleMesh. It joins the head unit over USB (through the hub)
  or BLE.
  - The Pico-LoRa hat then isn't needed on the relay board.
  - BattleMesh needs nothing new for this. One choice is the owner's: set `neverRoot` and BLE
    PIN pairing for that node too (both are BattleMesh build options that exist on the relay env
    only today), or keep it on USB.
- **Pros:** fully independent; each firmware does one thing; BattleMesh stays BattleMesh; cart
  features never wait on BattleMesh.
- **Cons:**
  - One more board (about $20 for a Heltec V3), one more USB device on the hub, and a firmware
    to write.
  - The cart I/O firmware is about a few hundred lines: relays, a sensor, a line protocol, a
    watchdog and boot-off.

## 5. Recommendation

1. **v1: stay on A.** It's built and tested in CI, and the separation already holds, because the
   mesh can't touch the relays without an enrolled controller. If a light sensor is wanted in v1,
   use a digital-threshold module on an `INPUT_n` role.
2. **Move to C when the box outgrows on/off and digital inputs:** analog sensors, dimming,
   box-side interlocks, anything Cart Dash would otherwise ask BattleMesh to add.
   - The Accessory service in Cart Dash (`relay-box-and-mesh-integration.md` §3) already hides
     who drives a relay, so swapping A for C is a new provider, not a redesign.
3. **Skip B.**

## 6. Decision

**Decided 2026-10-24 (owner): stay on A.** The relay board keeps running BattleMesh for both
messaging and relays. BattleMesh gains first-class analog reads as its own feature (Appendix A).
Cart Dash uses them locally over USB; analog values are not sent over the mesh.

## Appendix A. BattleMesh ideas (BattleMesh's own call; Cart Dash doesn't depend on them)

Each of these stands on its own merits for BattleMesh, including the ferry's sensor work on the
RAK4630.

- **Done in PR #46 (`a8da661`): the relay pulse race.**
  - **What it was:** the console task (core 0) and the node task (core 1) changed the pulse-timer
    table and drove relay pins without a shared lock.
  - **What could go wrong:** a pulse armed from the console and one from the mesh could take the
    same slot and leave a relay ON. A `write 1` landing as a pulse expired could be undone by the
    revert.
  - **The fix:** every write to a relay pin, and the pulse timers, now go through one blocking
    mutex.
- **Single owner for outputs.**
  - **Shape:** console, BLE and the mesh all post output commands to one task. Only that task
    touches output pins.
  - **Why:** it removes the race class by construction, and it gives one place for interlocks
    (maximum on-time, mutually exclusive relays).
  - **Portability:** it works the same on single-core nRF52.
- **Sensor task.**
  - **Shape:** blocking sensor I/O (RS485/Modbus, I2C, 1-Wire) in its own low-priority task,
    pinned to core 0 on ESP32 and an ordinary task on nRF52.
  - **Why:** a slow poll then never delays the radio or the 100 ms node tick.
- **Analog read for `ADC_n` roles.** `control gpio read` returns a digital level even for an
  analog role.
- **Relay env without WiFi.** WiFi/TCP/OTA are compiled into `waveshare_s3_relay_6ch`, but the
  cart uses USB and BLE. Leaving them out would shrink the exposed code and core 0's load.
