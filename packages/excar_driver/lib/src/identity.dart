import 'dart:typed_data';

import 'package:excar_tables/excar_tables.dart';

/// Fixed identification block: u16 words at byte addresses 122..139,
/// identical in every recovered table (FrameID, ConfigID, SWID, SWVer, MotID,
/// MotType, FWID, FWVer, EncType).
const int kIdentityAddr = 0x7A;
const int kIdentitySize = 18;

class ExcarIdentity {
  const ExcarIdentity({
    required this.frameId,
    required this.configId,
    required this.swId,
    required this.swVer,
    required this.motId,
    required this.motType,
    required this.fwId,
    required this.fwVer,
    this.encType,
  });

  final int frameId;
  final int configId;
  final int swId;
  final int swVer;
  final int motId;
  final int motType;
  final int fwId;
  final int fwVer;

  /// ExCarLIVE 4.4.0 reads EncType (138) only when FWID >= 3 and FWVer >= 1.
  final int? encType;

  /// Variable table for this firmware, e.g. `TFW-P0301`.
  String get table => tableName(fwId, fwVer);

  /// Decodes the 18-byte identity block (little-endian unless [bigEndian]).
  factory ExcarIdentity.fromBlock(Uint8List block, {bool bigEndian = false}) {
    if (block.length < kIdentitySize) {
      throw ArgumentError('identity block needs $kIdentitySize bytes');
    }
    final bd = ByteData.sublistView(block);
    final e = bigEndian ? Endian.big : Endian.little;
    int w(int i) => bd.getUint16(i * 2, e);
    final fwId = w(6), fwVer = w(7);
    return ExcarIdentity(
      frameId: w(0),
      configId: w(1),
      swId: w(2),
      swVer: w(3),
      motId: w(4),
      motType: w(5),
      fwId: fwId,
      fwVer: fwVer,
      encType: fwId >= 3 && fwVer >= 1 ? w(8) : null,
    );
  }

  Map<String, Object?> toJson() => {
        'frame_id': frameId,
        'config_id': configId,
        'sw_id': swId,
        'sw_ver': swVer,
        'mot_id': motId,
        'mot_type': motType,
        'fw_id': fwId,
        'fw_ver': fwVer,
        'enc_type': encType,
      };

  @override
  String toString() => 'ExcarIdentity(${toJson()})';
}
