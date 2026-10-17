import 'dart:convert';
import 'dart:typed_data';

import 'errors.dart';
import 'requests.dart';

/// GETINFO reply (FreeMASTER v3).
///
/// Owner's cart (2026-10-17): protVer 3, cfgFlags 0x00, dataBusWidth 1,
/// version 2.0, cmdBuffSize 43, recBuffSize 4132, recTimeBase 0x8064,
/// "CM7 FreeMASTER".
class BoardInfo {
  const BoardInfo({
    required this.protVer,
    required this.cfgFlags,
    required this.dataBusWidth,
    required this.globVerMajor,
    required this.globVerMinor,
    required this.cmdBuffSize,
    required this.recBuffSize,
    required this.recTimeBase,
    required this.description,
  });

  final int protVer;
  final int cfgFlags;
  final int dataBusWidth;
  final int globVerMajor;
  final int globVerMinor;
  final int cmdBuffSize;
  final int recBuffSize;
  final int recTimeBase;
  final String description;

  /// cfgFlags bit 0: target is big-endian.
  bool get bigEndian => cfgFlags & 0x01 != 0;

  /// cfgFlags bit 1: skip fast READVAR, always READMEM.
  bool get noFastReadVar => cfgFlags & 0x02 != 0;

  /// cfgFlags bit 3 (protVer >= 3): force 32-bit `_EX` addressing.
  bool get forceExtended => protVer >= 3 && cfgFlags & 0x08 != 0;

  static BoardInfo parse(List<int> data) {
    if (data.length < 6) {
      throw ExcarProtocolException('short GETINFO reply (${data.length} B)');
    }
    final cf = data[1];
    var rbs = 0, rtb = 0;
    if (data.length >= 10) {
      final bd = ByteData.sublistView(Uint8List.fromList(data.sublist(6, 10)));
      final e = cf & 0x01 != 0 ? Endian.big : Endian.little;
      rbs = bd.getUint16(0, e);
      rtb = bd.getUint16(2, e);
    }
    var descr = '';
    if (data.length > 10) {
      final end = (10 + getInfoDescrSize).clamp(0, data.length);
      final raw = data.sublist(10, end);
      final nul = raw.indexOf(0);
      descr =
          ascii.decode(nul < 0 ? raw : raw.sublist(0, nul), allowInvalid: true);
    }
    return BoardInfo(
      protVer: data[0],
      cfgFlags: cf,
      dataBusWidth: data[2],
      globVerMajor: data[3],
      globVerMinor: data[4],
      cmdBuffSize: data[5],
      recBuffSize: rbs,
      recTimeBase: rtb,
      description: descr,
    );
  }

  Map<String, Object> toJson() => {
        'prot_ver': protVer,
        'cfg_flags': cfgFlags,
        'data_bus_width': dataBusWidth,
        'glob_ver_major': globVerMajor,
        'glob_ver_minor': globVerMinor,
        'cmd_buff_size': cmdBuffSize,
        'rec_buff_size': recBuffSize,
        'rec_time_base': recTimeBase,
        'description': description,
      };

  @override
  String toString() => 'BoardInfo(${toJson()})';
}
