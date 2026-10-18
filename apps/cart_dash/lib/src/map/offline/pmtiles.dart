import 'dart:io' show gzip;
import 'dart:math' as math;
import 'dart:typed_data';

/// Reads PMTiles v3 archives (https://github.com/protomaps/PMTiles/blob/main/spec/v3/spec.md)
/// through a byte-range reader, e.g. HTTP range requests against a remote
/// Protomaps build. Just enough for Cart Dash's offline maps: header,
/// directories (root + leaves) and tile locations.
class PmTilesReader {
  PmTilesReader(this._read);

  /// Reads [length] bytes at [offset].
  final Future<Uint8List> Function(int offset, int length) _read;

  PmHeader? _header;
  final _leaves = <int, List<PmEntry>>{};
  List<PmEntry>? _root;

  Future<PmHeader> header() async {
    final h = _header;
    if (h != null) return h;
    // The header and the root directory both fit in the first 16 KiB.
    final first = await _read(0, 16384);
    final head = PmHeader.parse(first);
    _header = head;
    final rootEnd = head.rootDirOffset + head.rootDirLength;
    final rootBytes = rootEnd <= first.length
        ? Uint8List.sublistView(first, head.rootDirOffset, rootEnd)
        : await _read(head.rootDirOffset, head.rootDirLength);
    _root = parseDirectory(_decompress(rootBytes, head.internalCompression));
    return head;
  }

  /// Where tile z/x/y lives in the archive, or null when it is not stored.
  Future<PmTileRef?> locate(int z, int x, int y) async {
    final h = await header();
    final id = zxyToTileId(z, x, y);
    var dir = _root!;
    for (var depth = 0; depth < 4; depth++) {
      final e = findEntry(dir, id);
      if (e == null) return null;
      if (e.runLength > 0) {
        return PmTileRef(z, x, y, h.tileDataOffset + e.offset, e.length);
      }
      final leafAt = h.leafDirOffset + e.offset;
      dir = _leaves[leafAt] ??= parseDirectory(
          _decompress(await _read(leafAt, e.length), h.internalCompression));
    }
    return null;
  }

  /// Tile bytes as stored (see [PmHeader.tileCompression]).
  Future<Uint8List> raw(PmTileRef t) => _read(t.offset, t.length);

  static Uint8List _decompress(Uint8List b, int compression) =>
      switch (compression) {
        1 => b, // none
        2 => Uint8List.fromList(gzip.decode(b)),
        _ => throw UnsupportedError('PMTiles compression $compression'),
      };

  /// [b] decompressed per [compression] (tile bodies use this too).
  static Uint8List decompress(Uint8List b, int compression) =>
      _decompress(b, compression);
}

class PmHeader {
  const PmHeader({
    required this.rootDirOffset,
    required this.rootDirLength,
    required this.metadataOffset,
    required this.metadataLength,
    required this.leafDirOffset,
    required this.leafDirLength,
    required this.tileDataOffset,
    required this.tileDataLength,
    required this.internalCompression,
    required this.tileCompression,
    required this.tileType,
    required this.minZoom,
    required this.maxZoom,
  });

  final int rootDirOffset, rootDirLength;
  final int metadataOffset, metadataLength;
  final int leafDirOffset, leafDirLength;
  final int tileDataOffset, tileDataLength;

  /// 1 none, 2 gzip, 3 brotli, 4 zstd.
  final int internalCompression, tileCompression;

  /// 1 = Mapbox vector tiles.
  final int tileType;
  final int minZoom, maxZoom;

  static PmHeader parse(Uint8List b) {
    if (b.length < 127 ||
        String.fromCharCodes(b.sublist(0, 7)) != 'PMTiles' ||
        b[7] != 3) {
      throw const FormatException('not a PMTiles v3 archive');
    }
    final d = ByteData.sublistView(b);
    int u64(int o) => d.getUint64(o, Endian.little);
    return PmHeader(
      rootDirOffset: u64(8),
      rootDirLength: u64(16),
      metadataOffset: u64(24),
      metadataLength: u64(32),
      leafDirOffset: u64(40),
      leafDirLength: u64(48),
      tileDataOffset: u64(56),
      tileDataLength: u64(64),
      internalCompression: b[97],
      tileCompression: b[98],
      tileType: b[99],
      minZoom: b[100],
      maxZoom: b[101],
    );
  }
}

class PmEntry {
  const PmEntry(this.tileId, this.offset, this.length, this.runLength);
  final int tileId, offset, length, runLength;
}

/// A tile's bytes in the archive.
class PmTileRef {
  const PmTileRef(this.z, this.x, this.y, this.offset, this.length);
  final int z, x, y, offset, length;
}

/// Spec 3.2: varint count, then tile id deltas, run lengths, lengths and
/// offsets (0 = right after the previous entry).
List<PmEntry> parseDirectory(Uint8List b) {
  var pos = 0;
  int varint() {
    var shift = 0, out = 0;
    while (true) {
      final byte = b[pos++];
      out += (byte & 0x7f) * math.pow(2, shift).toInt();
      if (byte < 0x80) return out;
      shift += 7;
    }
  }

  final n = varint();
  final ids = List<int>.filled(n, 0);
  var last = 0;
  for (var i = 0; i < n; i++) {
    last += varint();
    ids[i] = last;
  }
  final runs = [for (var i = 0; i < n; i++) varint()];
  final lens = [for (var i = 0; i < n; i++) varint()];
  final offs = List<int>.filled(n, 0);
  for (var i = 0; i < n; i++) {
    final v = varint();
    offs[i] = (v == 0 && i > 0) ? offs[i - 1] + lens[i - 1] : v - 1;
  }
  return [
    for (var i = 0; i < n; i++) PmEntry(ids[i], offs[i], lens[i], runs[i])
  ];
}

/// The entry that holds [id]: the last with tileId <= id, if [id] is in its
/// run (a run length of 0 is a leaf directory, which holds any id after it).
PmEntry? findEntry(List<PmEntry> dir, int id) {
  var lo = 0, hi = dir.length - 1;
  while (lo <= hi) {
    final mid = (lo + hi) >> 1;
    final c = dir[mid].tileId;
    if (c == id) return dir[mid];
    if (c < id) {
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  if (hi < 0) return null;
  final e = dir[hi];
  if (e.runLength == 0) return e;
  return id - e.tileId < e.runLength ? e : null;
}

/// Spec 3.1: tiles of all lower zooms first, then the Hilbert index.
int zxyToTileId(int z, int x, int y) {
  if (z > 26) throw ArgumentError('zoom $z');
  final n = 1 << z;
  if (x < 0 || y < 0 || x >= n || y >= n) throw ArgumentError('$z/$x/$y');
  var acc = 0;
  for (var t = 0; t < z; t++) {
    acc += (1 << t) * (1 << t);
  }
  var d = 0, rx = 0, ry = 0, xx = x, yy = y;
  for (var s = n >> 1; s > 0; s >>= 1) {
    rx = (xx & s) > 0 ? 1 : 0;
    ry = (yy & s) > 0 ? 1 : 0;
    d += s * s * ((3 * rx) ^ ry);
    // rotate
    if (ry == 0) {
      if (rx == 1) {
        xx = s - 1 - xx;
        yy = s - 1 - yy;
      }
      final t = xx;
      xx = yy;
      yy = t;
    }
  }
  return acc + d;
}
