import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Loads the bundled Inter fonts and Material Icons so goldens show real
/// glyphs instead of the test font's boxes.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  TestWidgetsFlutterBinding.ensureInitialized();
  await loadCartFonts(fontsDir: '../../packages/cart_ui/fonts');
  return testMain();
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

  await load('packages/cart_ui/Inter', [
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold'])
      '$fontsDir/Inter-$w.ttf'
  ]);
  await load('packages/cart_ui/InterDisplay', [
    '$fontsDir/InterDisplay-Light.ttf',
    '$fontsDir/InterDisplay-Medium.ttf',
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
