// Spec 5.4 rule 4: only cart_core may import driver packages (lester_*,
// excar_*, serial_link*). Driver packages may import each other. Scans every
// Dart file and pubspec in the cart-dash repo, so a new package or app is
// covered without editing this test.
import 'dart:io';

import 'package:test/test.dart';

final _driverName = RegExp(r'^(lester_\w*|excar_\w*|serial_link\w*)$');
final _driverImport = RegExp(
    r'''^\s*(?:import|export)\s+['"]package:(lester_\w*|excar_\w*|serial_link\w*)/''',
    multiLine: true);
final _driverDep =
    RegExp(r'^\s+(lester_\w*|excar_\w*|serial_link\w*)\s*:', multiLine: true);
const _skipDirs = {'.dart_tool', 'build', '.git', 'node_modules', '.pub-cache'};

bool _allowed(String? package) =>
    package == 'cart_core' ||
    (package != null && _driverName.hasMatch(package));

/// Violations under [root] as `path: what`.
List<String> findViolations(Directory root) {
  final out = <String>[];
  void walk(Directory dir, String? package) {
    final pubspec = File('${dir.path}/pubspec.yaml');
    if (pubspec.existsSync()) {
      final text = pubspec.readAsStringSync();
      package =
          RegExp(r'^name:\s*(\S+)', multiLine: true).firstMatch(text)?.group(1);
      if (!_allowed(package)) {
        for (final m in _driverDep.allMatches(text)) {
          out.add('${pubspec.path}: depends on ${m.group(1)}');
        }
      }
    }
    for (final e in dir.listSync(followLinks: false)) {
      final name = e.uri.pathSegments.where((s) => s.isNotEmpty).last;
      if (e is Directory) {
        if (!_skipDirs.contains(name)) walk(e, package);
      } else if (e is File && name.endsWith('.dart') && !_allowed(package)) {
        for (final m in _driverImport.allMatches(e.readAsStringSync())) {
          out.add('${e.path}: imports package:${m.group(1)} '
              '(in ${package ?? 'no package'})');
        }
      }
    }
  }

  walk(root, null);
  return out;
}

void main() {
  test('only cart_core imports or depends on driver packages', () {
    final root = Directory('../..').absolute;
    expect(File('${root.path}/packages/cart_core/pubspec.yaml').existsSync(),
        isTrue,
        reason: 'run from packages/cart_core');
    final v = findViolations(root);
    expect(v, isEmpty, reason: v.join('\n'));
  });

  test('the scan sees cart_core and vehicle_bus (sanity)', () {
    final root = Directory('../..').absolute;
    expect(
        File('${root.path}/packages/cart_core/lib/src/cart_core.dart')
            .readAsStringSync(),
        contains("import 'package:lester_protocol/"));
    expect(Directory('${root.path}/packages/vehicle_bus/lib').existsSync(),
        isTrue);
  });

  group('the scanner itself', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('boundary'));
    tearDown(() => tmp.deleteSync(recursive: true));

    void pkg(String dir, String name,
        {String deps = '', Map<String, String> files = const {}}) {
      Directory('${tmp.path}/$dir/lib').createSync(recursive: true);
      File('${tmp.path}/$dir/pubspec.yaml')
          .writeAsStringSync('name: $name\ndependencies:\n$deps');
      files.forEach((p, c) => File('${tmp.path}/$dir/$p')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(c));
    }

    test('flags imports, exports and dependencies outside cart_core', () {
      pkg('packages/cart_core', 'cart_core',
          deps: '  lester_protocol:\n    path: x\n',
          files: {
            'lib/a.dart': "import 'package:excar_driver/excar_driver.dart';"
          });
      pkg('packages/excar_driver', 'excar_driver',
          files: {'lib/a.dart': "import 'package:excar_protocol/x.dart';"});
      pkg('packages/vehicle_bus', 'vehicle_bus',
          deps: '  excar_driver:\n    path: ../excar_driver\n',
          files: {
            'lib/a.dart': "import 'package:excar_driver/excar_driver.dart';",
            'test/b.dart': '  export "package:lester_ble/lester_ble.dart";',
            'lib/ok.dart': "import 'package:cart_core/cart_core.dart';\n"
                "// import 'package:lester_protocol/x.dart' in a comment",
          });
      pkg('apps/cart_dash', 'cart_dash',
          files: {'lib/main.dart': "import 'package:serial_link/x.dart';"});
      File('${tmp.path}/tool.dart')
          .writeAsStringSync("import 'package:lester_protocol/x.dart';");
      final v = findViolations(tmp);
      expect(v.where((s) => s.contains('vehicle_bus')), hasLength(3));
      expect(v.where((s) => s.contains('cart_dash')), hasLength(1));
      expect(v.where((s) => s.contains('tool.dart')), hasLength(1));
      expect(v.where((s) => s.contains('cart_core')), isEmpty);
      expect(v.where((s) => s.contains('excar_driver/lib')), isEmpty);
      expect(v, hasLength(5));
    });
  });
}
