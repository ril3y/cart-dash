import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Loads the bundled Montserrat fonts and Material Icons so goldens show real
/// glyphs instead of the test font's boxes.
///
/// Goldens are recorded on macOS. Linux draws text with slightly different
/// anti-aliasing, so CI on Linux sets `CARTDASH_GOLDENS=render-only`: every
/// golden test still builds, lays out and paints its screen (an overflow or
/// exception still fails), and its reference image must exist, be a PNG and
/// have the rendered size. Only the pixel-by-pixel comparison is skipped; it
/// runs on macOS (locally, and in CI's goldens job).
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  TestWidgetsFlutterBinding.ensureInitialized();
  await loadCartFonts(fontsDir: '../../packages/cart_ui/fonts');
  if (Platform.environment['CARTDASH_GOLDENS'] == 'render-only') {
    goldenFileComparator = _RenderOnly(goldenFileComparator);
  }
  return testMain();
}

/// Checks the reference image but skips the pixel comparison (see
/// [testExecutable]). Updating goldens is refused, so Linux renders never
/// replace them.
class _RenderOnly extends GoldenFileComparator {
  _RenderOnly(this._inner);
  final GoldenFileComparator _inner;

  @override
  Future<bool> compare(Uint8List imageBytes, Uri golden) async {
    final inner = _inner;
    if (inner is! LocalFileComparator) {
      throw StateError('render-only goldens need the local comparator');
    }
    final file = File.fromUri(inner.basedir.resolveUri(golden));
    if (!file.existsSync()) {
      throw TestFailure('Golden "$golden": no reference image at ${file.path}');
    }
    final want = await _decodedSize(file.readAsBytesSync());
    if (want == null) {
      throw TestFailure('Golden "$golden": the reference is not a PNG that '
          'decodes');
    }
    final got = await _decodedSize(imageBytes);
    if (got == null || got != want) {
      throw TestFailure('Golden "$golden": rendered ${got ?? 'nothing'}, '
          'reference is $want');
    }
    return true;
  }

  /// Width and height of a PNG that decodes fully, or null.
  static Future<(int, int)?> _decodedSize(Uint8List bytes) async {
    const png = [137, 80, 78, 71, 13, 10, 26, 10];
    if (bytes.length < png.length) return null;
    for (var i = 0; i < png.length; i++) {
      if (bytes[i] != png[i]) return null;
    }
    ui.Codec? codec;
    try {
      codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final size = (frame.image.width, frame.image.height);
      frame.image.dispose();
      return size;
    } on Object {
      return null;
    } finally {
      codec?.dispose();
    }
  }

  @override
  Future<void> update(Uri golden, Uint8List imageBytes) =>
      throw StateError('CARTDASH_GOLDENS=render-only: goldens are updated on '
          'macOS only');

  @override
  Uri getTestUri(Uri key, int? version) => _inner.getTestUri(key, version);
}

Future<void> loadCartFonts({required String fontsDir}) async {
  Future<void> load(String family, List<String> files) async {
    final loader = FontLoader(family);
    for (final f in files) {
      final bytes = File(f).readAsBytesSync();
      loader.addFont(Future.value(ByteData.sublistView(bytes)));
    }
    await loader.load();
  }

  await load('packages/cart_ui/Montserrat', [
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold'])
      '$fontsDir/Montserrat-$w.ttf'
  ]);
  final icons = _materialIcons();
  if (icons != null) await load('MaterialIcons', [icons]);
}

String? _materialIcons() {
  const rel = 'bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf';
  final root = Platform.environment['FLUTTER_ROOT'];
  if (root != null && File('$root/$rel').existsSync()) return '$root/$rel';
  var dir = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 10; i++) {
    final f = File('${dir.path}/$rel');
    if (f.existsSync()) return f.path;
    dir = dir.parent;
  }
  return null;
}
