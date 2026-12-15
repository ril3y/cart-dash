// Compiles a mini-app `.rfwtxt` source into the binary `.rfw` blob the app
// loads at runtime. Pure Dart, uses rfw's text parser + binary encoder.
//
// Usage:
//   dart run tool/compile_miniapp.dart <path/to/ui.rfwtxt> [out.rfw]
//
// With no output path, writes alongside the source with a `.rfw` extension.
// Parsing the text format is intentionally a build-time step (the runtime only
// ever decodes the binary blob), so this tool lives under tool/ and is never
// shipped into the app.
import 'dart:io';

import 'package:rfw/formats.dart' show parseLibraryFile, encodeLibraryBlob;

void main(List<String> args) {
  if (args.isEmpty || args.length > 2) {
    stderr.writeln('usage: dart run tool/compile_miniapp.dart '
        '<ui.rfwtxt> [out.rfw]');
    exit(64);
  }
  final srcPath = args[0];
  final src = File(srcPath);
  if (!src.existsSync()) {
    stderr.writeln('compile_miniapp: no such file: $srcPath');
    exit(66);
  }
  final outPath = args.length == 2
      ? args[1]
      : srcPath.replaceFirst(RegExp(r'\.rfwtxt$'), '.rfw');
  if (outPath == srcPath) {
    stderr.writeln('compile_miniapp: source must end in .rfwtxt');
    exit(64);
  }

  try {
    final library =
        parseLibraryFile(src.readAsStringSync(), sourceIdentifier: srcPath);
    File(outPath).writeAsBytesSync(encodeLibraryBlob(library));
    stdout.writeln('compile_miniapp: wrote $outPath');
  } on Object catch (e) {
    stderr.writeln('compile_miniapp: parse error in $srcPath:\n$e');
    exit(65);
  }
}
