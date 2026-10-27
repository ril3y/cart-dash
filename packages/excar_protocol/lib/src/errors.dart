import 'status.dart';

/// Base class for every framing / protocol problem.
class ExcarProtocolException implements Exception {
  ExcarProtocolException(this.message);
  final String message;
  @override
  // Names the subclass in logs; the app is not built with --obfuscate.
  // ignore: no_runtimetype_tostring
  String toString() => '$runtimeType: $message';
}

/// A reply whose bytes after the SOB do not sum to 0 mod 256.
///
/// Never repair such a frame: resend the identical request instead.
class ChecksumException extends ExcarProtocolException {
  ChecksumException(this.body) : super('reply checksum error: ${_hex(body)}');
  final List<int> body;
}

/// Attempt to encode an opcode outside the read-only whitelist.
class ForbiddenOpcodeException extends ExcarProtocolException {
  ForbiddenOpcodeException(this.cmd)
      : super('opcode 0x${cmd.toRadixString(16).padLeft(2, '0')} is not a '
            'whitelisted read-only command; refusing to encode it');
  final int cmd;
}

/// A well-formed reply carrying an error status (>= 0x80).
class TargetStatusException extends ExcarProtocolException {
  TargetStatusException(this.status)
      : super('target status 0x${status.toRadixString(16).padLeft(2, '0')} '
            '(${statusName(status)})');
  final int status;
}

String _hex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join(' ');
