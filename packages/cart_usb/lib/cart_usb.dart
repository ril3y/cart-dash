/// Cart Dash's USB serial ports: the Dart side of `cartdash/usb`
/// (apps/cart_dash/android/.../UsbChannel.kt).
///
/// Why our own channel: the `usb_serial` plugin (0.5.2) sits on felHR85
/// UsbSerial 6.1.0, whose `USB_TIMEOUT` is 0. Its bulk writes and control
/// transfers waited forever in the kernel when the relay box stopped taking
/// data (K706, 2026-10-28): a thread in uninterruptible sleep in
/// `usb_start_wait_urb`, an ANR, and a process Android could not kill. And
/// the plugin ran `setDTR`/`setRTS`/`close` on the Android main thread.
///
/// Here every call has two bounds: the native side passes a finite timeout
/// to every `bulkTransfer`/`controlTransfer` and never does USB I/O on the
/// main thread, and this side gives up on any reply that does not come
/// ([UsbTimeout]). A port that timed out is closed; its owner reconnects.
library;

export 'src/cart_usb.dart';
