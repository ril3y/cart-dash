/// FreeMASTER (legacy serial v3) command codes that this package can encode.
///
/// EXCAR / Bintelli controllers are only ever *read*. There is deliberately no
/// constant, builder or enum value for any write command in this package: the
/// only way to put a command byte on the wire is [encodeCommand], and it
/// refuses everything outside [kReadOnlyOpcodes].
library;

/// GETINFO: board/protocol description (35 data bytes in the reply).
const int cmdGetInfo = 0xC0;

/// READMEM: `size, addr16` -> `size` bytes. Sent only for an unknown
/// firmware, once, at connect (the read-mode probe, spec 4.2).
const int cmdReadMem = 0x01;

/// READMEM_EX: `size, addr32` -> `size` bytes. The only read the CM7 firmware
/// on the owner's cart accepts (verified 2026-10-17).
const int cmdReadMemEx = 0x04;

/// Data bytes of a READMEM request: `size, addr16`.
const int readMemDataLength = 3;

/// Data bytes of a READMEM_EX request: `size, addr32`.
const int readMemExDataLength = 5;

/// THE whitelist (spec 4.2): `{0xC0 GETINFO, 0x01 READMEM, 0x04 READMEM_EX}`.
/// Single source of truth for every opcode that may be encoded, mirrored
/// (and tested against) `assets/opcode_whitelist.json`, which the Python TCP
/// bridge also checks.
///
/// GETINFOBRIEF (C8) and every READVAR form (D0-D2, E0-E2) are deliberately
/// NOT included, although they are reads: the approved spec allows only
/// these three. None of them can change controller state.
const Map<int, String> kReadOnlyOpcodes = {
  cmdGetInfo: 'GETINFO',
  cmdReadMem: 'READMEM',
  cmdReadMemEx: 'READMEM_EX',
};

/// True when [cmd] is in [kReadOnlyOpcodes].
bool isReadOnlyOpcode(int cmd) => kReadOnlyOpcodes.containsKey(cmd);

/// Name of a whitelisted opcode, else `0xNN`.
String opcodeName(int cmd) =>
    kReadOnlyOpcodes[cmd] ?? '0x${cmd.toRadixString(16).padLeft(2, '0')}';

/// "Fast" commands (>= 0xC0) carry no LEN byte.
bool isFastCommand(int cmd) => cmd >= 0xC0;

/// Payload length of a fast command, encoded in CMD bits 4-5:
/// `((cmd & 0x30) >> 4) * 2` (0, 2 or 4 address bytes).
int fastPayloadLength(int cmd) => ((cmd & 0x30) >> 4) * 2;
