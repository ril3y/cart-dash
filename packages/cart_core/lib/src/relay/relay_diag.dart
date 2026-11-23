/// The relay box's link diagnostics: one line per event that matters for
/// "why did the relay box go offline" (link lost or ready, a command left
/// unanswered, a write the box would not take, a USB reset and how it went).
///
/// The app points [sink] at a file that survives a restart (the head unit's
/// logcat is flooded within minutes); without one the lines are printed.
/// Each line starts with the wall time.
abstract final class RelayDiag {
  /// Where the lines go (the app's diagnostics file); null prints them.
  static void Function(String line)? sink;

  /// The clock for the timestamps (tests).
  static DateTime Function() now = DateTime.now;

  static void log(String event) {
    final line = '${now().toIso8601String()} $event';
    final s = sink;
    if (s != null) {
      s(line);
    } else {
      // ignore: avoid_print -- the fallback when the app gave no file.
      print('relay: $line');
    }
  }
}

/// A transport that can reset its device's USB port, for a relay box whose
/// USB console is stuck though the box runs on (BM2 on TinyUSB after a USB
/// bus suspend: the box stays enumerated, takes no data and says nothing,
/// and only a bus reset or a power cycle brings it back; K706, 2026-11-22).
/// `cart_mesh`'s USB transport implements it.
abstract interface class UsbResettable {
  /// Reset the device's USB port before the next open; [why] goes to the
  /// diagnostics. The transport limits how often it resets.
  void resetBeforeNextOpen(String why);

  /// USB resets done since the transport was made.
  int get usbResets;
}
