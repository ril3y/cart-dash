# excar_protocol

Pure-Dart, **read-only** FreeMASTER (legacy serial v3) framing for the EXCAR /
Bintelli motor controller (CM7 FreeMASTER target, 38400 8N1).

- `encodeCommand` is the only way to produce a command frame and throws
  `ForbiddenOpcodeException` for anything outside `kReadOnlyOpcodes`
  (GETINFO C0, GETINFOBRIEF C8, READMEM 01, READMEM_EX 04, READVAR D0-D2,
  READVAR_EX E0-E2). There is no write API. The same list lives in
  `assets/opcode_whitelist.json`, which `tools/excar_tcp_bridge.py` and the
  tests check against.
- `ResponseReader`: byte-at-a-time reply state machine (garbage/echo tolerant,
  0x40 length-byte status handled defensively). A bad checksum throws
  `ChecksumException`; callers resend the identical frame, never repair.
- `package:excar_protocol/target.dart` exposes `encodeResponse` for
  simulators and tests only.

Test vectors in `test/vectors/` are the real 2026-10-17 captures from the
owner's cart (copied from `bintelli-excar/captures/hw/`), including the
bit-flipped replies.
