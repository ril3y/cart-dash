// Ported from BattleMesh 2.0 (BM2): battlemesh2/app/lib/protocol/boot_detector.dart
// at commit c63d0f1 (read-only port for Cart Dash; see
// packages/bm2_client/README.md for what changed and why).
/// BootDetector (plan §3 `boot_detector.dart`, §5.2 rule 4).
///
/// LAYER 1 — pure Dart, no Flutter/plugin/DB imports (plan §3 hard rule).
library;

/// Banner pattern set — table-driven, versioned (plan §3). The v1 set (plan
/// §5.2 rule 4): `BattleMesh 2.0`, `=====`, `[OK] … started` — plus two
/// patterns measured from the real cold-boot capture
/// (test/fixtures/transcripts/cold_boot.bin): the ESP32-S3 ROM's `ESP-ROM:`
/// line (the EARLIEST reboot tell on the wire, arriving seconds before the
/// BM2 banner) and the `=== BattleMesh … ===` platform preamble.
///
/// No reboot heuristics beyond the banner (plan §5.3: the prompt-train /
/// seq-regression backstop was REJECTED — seq isn't on the wire today).
class BootDetector {
  /// Version tag of the pattern table, bumped when firmware banner text
  /// changes so fixture drift is traceable.
  static const String patternsVersion = 'v1';

  /// The ordered pattern table. Any single hit marks the line as banner; the
  /// session treats any hit as a reboot signal and is idempotent across the
  /// several hits one real boot produces.
  static final List<RegExp> patterns = <RegExp>[
    // "=================================" separator lines (5+ equals only).
    RegExp(r'^\s*={5,}\s*$'),
    // " BattleMesh 2.0" banner title (leading space on the real wire).
    RegExp(r'^\s*BattleMesh 2\.0\s*$'),
    // "[OK] BattleMesh 2.0 started".
    RegExp(r'^\[OK\] .+ started$'),
    // "=== BattleMesh ESP32-S3 Platform ===" preamble (cold_boot.bin).
    RegExp(r'^=== BattleMesh .+ ===$'),
    // "ESP-ROM:esp32s3-20210327" — first bytes out of a resetting ESP32-S3.
    RegExp(r'^ESP-ROM:'),
  ];

  /// True when [line] belongs to the boot banner set. The session treats any
  /// hit as a reboot signal: framer.reset(), dedup reset, abortAll(reboot) →
  /// BOOT_WAIT (plan §5.3).
  bool isBannerLine(String line) {
    for (final pattern in patterns) {
      if (pattern.hasMatch(line)) return true;
    }
    return false;
  }
}
