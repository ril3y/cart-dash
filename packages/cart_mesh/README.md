# cart_mesh

The Flutter half of Cart Dash's relay box link (the plugin cannot live in
pure-Dart `cart_core`). Like `cart_ble`, it hands the app only plain values
and an opaque connector: `usbMeshConnector` for `CartCore.create(meshConnector:)`.

## UsbNodeTransport

The BM2 console over the box's native USB (0x303A:0x1001), on the
`usb_serial` 0.5.2 plugin the app already uses for the EXCAR cable:

- **Line discipline `dtrHighRtsLow`**: once after open, RTS low then DTR
  high; never touched again; never 1200 baud (it reboots the box into the
  ROM loader). The plugin raises DTR+RTS together on open and drops both on
  close; neither passes through the reset dance's first step (verify on the
  QF001, P1b).
- **Always drains** while open, so the box's USB console never blocks.
- Attach/detach from the plugin's USB events: detach is a `PortGone` on the
  byte stream; the session re-opens with its own backoff.
- Skips the ROM loader ("USB JTAG/serial debug unit") and any other VID:PID.
- A refused open says "Another app has the relay box" (the BM2 phone app
  filters the same VID:PID).

## No BLE

USB is the only link (owner, 2026-10-27): the box is wired to a head-unit USB
port through the hub it shares with the EXCAR cable, and Cart Dash never talks
to it over BLE. There is no NUS transport and no transport choice. If the
port lists no USB devices at all (the head unit flipped it to device mode,
`persist.sys.qf.usb.debug`), the transport reports "No USB host" rather than
"not attached".
