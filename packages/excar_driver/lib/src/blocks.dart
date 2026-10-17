import 'package:excar_tables/excar_tables.dart';

/// A contiguous READMEM span covering several variables.
class ReadBlock {
  ReadBlock(this.start, this.size, this.vars);
  final int start;
  final int size;
  final List<VarDef> vars;

  int get end => start + size;

  @override
  String toString() =>
      'ReadBlock(0x${start.toRadixString(16)}+$size: ${vars.map((v) => v.name).join(',')})';
}

/// Groups variables into READMEM spans no longer than [maxChunk] bytes,
/// bridging gaps of up to [maxGap] bytes. Exact port of Python
/// `Controller.plan_blocks`, so the frames on the wire are identical to the
/// workbench client's (which lets real captures be replayed byte-for-byte).
List<ReadBlock> planBlocks(Iterable<VarDef> vars, int maxChunk,
    {int maxGap = 16}) {
  final sorted = vars.toList()..sort((a, b) => a.addr.compareTo(b.addr));
  final blocks = <ReadBlock>[];
  for (final v in sorted) {
    if (blocks.isNotEmpty) {
      final last = blocks.last;
      final end = v.addr + v.size;
      if (v.addr - (last.start + last.size) <= maxGap &&
          end - last.start <= maxChunk) {
        final size =
            last.size > end - last.start ? last.size : end - last.start;
        blocks[blocks.length - 1] =
            ReadBlock(last.start, size, [...last.vars, v]);
        continue;
      }
    }
    blocks.add(ReadBlock(v.addr, v.size, [v]));
  }
  return blocks;
}
