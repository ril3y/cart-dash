/// FreeMASTER (legacy serial v3) command codes that this package can encode.
///
/// EXCAR / Bintelli controllers are only ever *read*. There is deliberately no
/// constant, builder or enum value for any write command in this package: the
/// only way to put a command byte on the wire is [encodeCommand], and it
/// refuses everything outside [kReadOnlyOpcodes].
library;

/// GETINFO: board/protocol description (35 data bytes in the reply).
const int cmdGetInfo = 0xC0;

/// GETINFOBRIEF: short board description (vendor tool sends it only when
/// GETINFO is refused; kept for completeness, never sent by the driver).
const int cmdGetInfoBrief = 0xC8;

/// READMEM: `size, addr16` -> `size` bytes.
const int cmdReadMem = 0x01;

/// READMEM_EX: `size, addr32` -> `size` bytes. The only read the CM7 firmware
/// on the owner's cart accepts (verified 2026-10-17).
const int cmdReadMemEx = 0x04;

/// READVAR8/16/32: `addr16` -> 1/2/4 bytes.
const int cmdReadVar8 = 0xD0;
const int cmdReadVar16 = 0xD1;
const int cmdReadVar32 = 0xD2;

/// READVAR8/16/32_EX: `addr32` -> 1/2/4 bytes.
const int cmdReadVar8Ex = 0xE0;
const int cmdReadVar16Ex = 0xE1;
const int cmdReadVar32Ex = 0xE2;

/// THE whitelist. Single source of truth for every opcode that may be encoded,
/// mirrored (and tested against) `assets/opcode_whitelist.json`, which the
/// Python TCP bridge also checks.
///
/// None of these commands can change controller state.
const Map<int, String> kReadOnlyOpcodes = {
  cmdGetInfo: 'GETINFO',
  cmdGetInfoBrief: 'GETINFOBRIEF',
  cmdReadMem: 'READMEM',
  cmdReadMemEx: 'READMEM_EX',
  cmdReadVar8: 'READVAR8',
  cmdReadVar16: 'READVAR16',
  cmdReadVar32: 'READVAR32',
  cmdReadVar8Ex: 'READVAR8_EX',
  cmdReadVar16Ex: 'READVAR16_EX',
  cmdReadVar32Ex: 'READVAR32_EX',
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
