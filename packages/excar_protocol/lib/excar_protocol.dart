/// FreeMASTER v3 framing for EXCAR / Bintelli controllers: read-only
/// commands, plus the reviewed tuning-write encoder in `tuning_write.dart`
/// (reachable only in a `CARTDASH_CONTROLLER_WRITES` build; docs/safety.md).
///
/// Every frame this library can produce goes through [encodeCommand], which
/// refuses opcodes outside [kReadOnlyOpcodes]. There is no write API.
library;

export 'src/board_info.dart';
export 'src/capture.dart';
export 'src/errors.dart';
export 'src/framing.dart'
    show
        sob,
        checksum,
        checksumOk,
        stuff,
        encodeCommand,
        slowDataLength,
        iterFrames,
        hexBytes,
        parseHex,
        HostFrame,
        parseHostBody;
export 'src/opcodes.dart';
export 'src/requests.dart';
export 'src/response_reader.dart' show ExcarResponse, ResponseReader;
export 'src/status.dart';
