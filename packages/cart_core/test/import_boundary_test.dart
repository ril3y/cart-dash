// Spec 5.4 rule 4: only cart_core (and its Flutter halves, cart_ble and
// cart_mesh) may import driver packages (lester_*, excar_*, serial_link*,
// bm2_*; relay-box-and-mesh-integration.md §4.3). Driver packages may import each other. Scans every
// Dart file and pubspec in the cart-dash repo, so a new package or app is
// covered without editing this test.
import 'dart:io';

import 'package:test/test.dart';

final _driverName = RegExp(r'^(lester_\w*|excar_\w*|serial_link\w*|bm2_\w*)$');

/// Every import / export / part directive and its URI (multi-line safe).
final _directive =
    RegExp(r'''^\s*(import|export|part)\s+['"]([^'"]+)['"]''', multiLine: true);
final _driverPackageUri =
    RegExp(r'^package:(lester_\w*|excar_\w*|serial_link\w*|bm2_\w*)/');

/// A relative or file path that reaches into a driver package directory
/// (`.../excar_driver/lib/...`) or into the charger-kit checkout.
final _driverPath = RegExp(r'(?:^|[/\\])'
    r'(lester_\w*|excar_\w*|serial_link\w*|bm2_\w*|charger-kit)[/\\]');
final _driverDep = RegExp(
    r'^\s+(lester_\w*|excar_\w*|serial_link\w*|bm2_\w*)\s*:',
    multiLine: true);

/// `path:` dependency values pointing at a driver package or charger-kit.
final _pathDep = RegExp(r'''^\s+path:\s*['"]?([^\s'"#]+)''', multiLine: true);

/// Why [uri] (from an import/export/part directive) is a driver reference,
/// or null.
String? driverReference(String uri) {
  final pkg = _driverPackageUri.firstMatch(uri);
  if (pkg != null) return 'package:${pkg.group(1)}';
  if (uri.startsWith('package:') || uri.startsWith('dart:')) return null;
  final m = _driverPath.firstMatch(uri);
  return m == null ? null : 'path into ${m.group(1)}';
}

// `.claude` holds agent worktrees: other checkouts of this repo, not its code.
const _skipDirs = {
  '.dart_tool',
  'build',
  '.git',
  'node_modules',
  '.pub-cache',
  '.claude',
};

/// cart_ble and cart_mesh are the Flutter halves of cart_core (the BLE and
/// USB plugins cannot live in pure Dart); they hand the app only plain
/// values and opaque connectors.
bool _allowed(String? package) =>
    package == 'cart_core' ||
    package == 'cart_ble' ||
    package == 'cart_mesh' ||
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
        for (final m in _pathDep.allMatches(text)) {
          final d = _driverPath.firstMatch('${m.group(1)}/');
          if (d != null) {
            out.add('${pubspec.path}: path dependency into ${d.group(1)}');
          }
        }
      }
    }
    for (final e in dir.listSync(followLinks: false)) {
      final name = e.uri.pathSegments.where((s) => s.isNotEmpty).last;
      if (e is Directory) {
        if (!_skipDirs.contains(name)) walk(e, package);
      } else if (e is File && name.endsWith('.dart') && !_allowed(package)) {
        for (final m in _directive.allMatches(e.readAsStringSync())) {
          final why = driverReference(m.group(2)!);
          if (why != null) {
            out.add('${e.path}: ${m.group(1)}s $why '
                '(in ${package ?? 'no package'})');
          }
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
      pkg('packages/cart_mesh', 'cart_mesh',
          deps: '  bm2_client:\n    path: ../bm2_client\n',
          files: {
            'lib/a.dart': "import 'package:bm2_client/bm2_client.dart';"
          });
      pkg('packages/cart_ui', 'cart_ui',
          files: {'lib/a.dart': "import 'package:bm2_client/testing.dart';"});
      File('${tmp.path}/tool.dart')
          .writeAsStringSync("import 'package:lester_protocol/x.dart';");
      final v = findViolations(tmp);
      // vehicle_bus: the dependency (by name and by path), lib and test.
      expect(v.where((s) => s.contains('vehicle_bus')), hasLength(4));
      expect(v.where((s) => s.contains('cart_dash')), hasLength(1));
      expect(v.where((s) => s.contains('tool.dart')), hasLength(1));
      expect(v.where((s) => s.contains('cart_core')), isEmpty);
      expect(v.where((s) => s.contains('excar_driver/lib')), isEmpty);
      expect(v.where((s) => s.contains('cart_mesh')), isEmpty);
      expect(v.where((s) => s.contains('cart_ui')).single,
          contains('package:bm2_client'));
      expect(v, hasLength(7));
    });

    test('flags relative-path imports, parts and path deps into drivers', () {
      pkg('packages/excar_driver', 'excar_driver',
          files: {'lib/excar_driver.dart': '// driver'});
      pkg('apps/cart_dash', 'cart_dash',
          deps: '\t  sneaky:\n      path:   ../../packages/excar_driver\n'
              '  kit:\n    path: "../../../charger-kit/packages/x"\n'
              '  ok:\n    path: ../../packages/vehicle_bus\n',
          files: {
            'lib/a.dart':
                "import '../../../packages/excar_driver/lib/excar_driver.dart';",
            // ignore: missing_whitespace_between_adjacent_strings -- a path.
            'lib/b.dart': "export '../../../../charger-kit/packages/"
                "lester_protocol/lib/lester_protocol.dart' show X;",
            'lib/c.dart': "part '../../../packages/serial_link_x/lib/p.dart';",
            'lib/d.dart': "import\n    '../../lester_ble/lib/l.dart';",
            'lib/ok.dart': "import 'src/excar_view.dart';\n"
                "import '../../vehicle_bus/lib/vehicle_bus.dart';\n"
                "import 'package:cart_core/cart_core.dart';",
          });
      final v = findViolations(tmp);
      expect(v.where((s) => s.contains('a.dart')).single,
          contains('path into excar_driver'));
      expect(v.where((s) => s.contains('b.dart')).single,
          contains('path into charger-kit'));
      expect(v.where((s) => s.contains('c.dart')).single, contains('parts'));
      expect(v.where((s) => s.contains('d.dart')), hasLength(1));
      expect(v.where((s) => s.contains('ok.dart')), isEmpty);
      expect(v.where((s) => s.contains('path dependency')), hasLength(2));
      expect(v, hasLength(6));
    });

    test('driverReference', () {
      expect(driverReference('package:excar_driver/x.dart'),
          'package:excar_driver');
      expect(driverReference('package:cart_core/cart_core.dart'), isNull);
      expect(driverReference('dart:io'), isNull);
      expect(driverReference('../excar_tables/lib/t.dart'),
          'path into excar_tables');
      expect(driverReference('src/excar_source.dart'), isNull);
      expect(driverReference('package:bm2_client/testing.dart'),
          'package:bm2_client');
      expect(driverReference('../../packages/bm2_client/lib/x.dart'),
          'path into bm2_client');
    });
  });
}
