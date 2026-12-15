/// Facts read from the repo's files (pubspecs, Dart sources, Markdown):
/// the workspace's packages, the driver import rule, the dart-defines the
/// code reads, and the repo paths the docs name.
library;

import 'dart:io';

import 'bus_tables.dart' show cell;

/// One package or app with a pubspec.
class PackageInfo {
  PackageInfo(this.folder, this.name, this.description, this.dependencies);

  /// Repo-relative folder, e.g. `packages/cart_core`.
  final String folder;
  final String name;
  final String description;

  /// Names under `dependencies:` (not dev), with their `path:` when local.
  final Map<String, String?> dependencies;

  /// The description's first sentence.
  String get purpose {
    final flat = description.replaceAll(RegExp(r'\s+'), ' ').trim();
    final m = RegExp(r'^(.*?[.!?])(\s|$)').firstMatch(flat);
    return m?.group(1) ?? flat;
  }
}

/// Every `packages/*` and `apps/*` folder with a pubspec, by folder name.
List<PackageInfo> workspacePackages(Directory root) {
  final out = <PackageInfo>[];
  for (final group in ['apps', 'packages']) {
    final dir = Directory('${root.path}/$group');
    if (!dir.existsSync()) continue;
    final folders = dir.listSync().whereType<Directory>().toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final f in folders) {
      final pubspec = File('${f.path}/pubspec.yaml');
      if (!pubspec.existsSync()) continue;
      final name = f.uri.pathSegments.where((s) => s.isNotEmpty).last;
      out.add(parsePubspec('$group/$name', pubspec.readAsStringSync()));
    }
  }
  return out;
}

/// The few pubspec fields the docs use (a line-based reader: these
/// pubspecs are plain, two-space YAML).
PackageInfo parsePubspec(String folder, String text) {
  final lines = text.split('\n');
  final name =
      RegExp(r'^name:\s*(\S+)', multiLine: true).firstMatch(text)!.group(1)!;
  final desc = StringBuffer();
  final deps = <String, String?>{};
  String? section;
  String? dep;
  for (final line in lines) {
    if (line.trim().isEmpty || line.trimLeft().startsWith('#')) continue;
    final indent = line.length - line.trimLeft().length;
    if (indent == 0) {
      final m = RegExp(r'^(\w+):\s*(.*)$').firstMatch(line);
      section = m?.group(1);
      dep = null;
      if (section == 'description') {
        final v = m!.group(2)!.trim();
        if (v.isNotEmpty && !v.startsWith('>') && !v.startsWith('|')) {
          desc.write(v);
        }
      }
      continue;
    }
    if (section == 'description') {
      desc.write(' ${line.trim()}');
    } else if (section == 'dependencies') {
      if (indent == 2) {
        dep = RegExp(r'^\s+([\w-]+):').firstMatch(line)?.group(1);
        if (dep != null) deps[dep] = null;
      } else if (dep != null) {
        final p = RegExp(r'''^\s+path:\s*['"]?([^\s'"#]+)''').firstMatch(line);
        if (p != null) deps[dep] = p.group(1);
      }
    }
  }
  return PackageInfo(folder, name, desc.toString().trim(), deps);
}

/// The driver import rule as `packages/cart_core/test/import_boundary_test.dart`
/// states it (read from that file, so it stays the one source of truth):
/// which package names are driver packages, and which other packages may
/// import them.
class DriverRule {
  DriverRule(this.driverName, this.allowedImporters);

  final RegExp driverName;
  final Set<String> allowedImporters;

  bool isDriver(String package) => driverName.hasMatch(package);

  bool mayImportDrivers(String package) =>
      isDriver(package) || allowedImporters.contains(package);
}

DriverRule readDriverRule(Directory root) {
  final src =
      File('${root.path}/packages/cart_core/test/import_boundary_test.dart')
          .readAsStringSync();
  final pattern = RegExp(r"_driverName\s*=\s*RegExp\(r'([^']+)'\)")
      .firstMatch(src)
      ?.group(1);
  final allowedFn =
      RegExp(r'bool _allowed\(.*?\)\s*=>(.*?);', dotAll: true).firstMatch(src);
  if (pattern == null || allowedFn == null) {
    throw const FormatException(
        'import_boundary_test.dart no longer has _driverName / _allowed');
  }
  final allowed = {
    for (final m
        in RegExp(r"package == '(\w+)'").allMatches(allowedFn.group(1)!))
      m.group(1)!
  };
  return DriverRule(RegExp(pattern), allowed);
}

/// The package table for docs/reference/packages.md.
String packagesTable(Directory root) {
  final rule = readDriverRule(root);
  final pkgs = workspacePackages(root);
  final local = {for (final p in pkgs) p.name};
  final out = StringBuffer()
    ..writeln()
    ..writeln('${pkgs.length} packages and apps. "Purpose" is the first '
        "sentence of each pubspec's `description`.")
    ..writeln()
    ..writeln('| Package | Folder | Purpose | Local dependencies '
        '| Driver imports |')
    ..writeln('|---|---|---|---|---|');
  for (final p in pkgs) {
    final deps = [
      for (final e in p.dependencies.entries)
        if (e.value != null)
          local.contains(e.key)
              ? '`${e.key}`'
              : '`${e.key}` (${cell(e.value!.contains('charger-kit') ? 'charger-kit' : e.value!)})'
    ];
    final drivers = rule.isDriver(p.name)
        ? 'driver package'
        : rule.mayImportDrivers(p.name)
            ? 'allowed'
            : 'not allowed';
    out.writeln('| `${p.name}` | `${p.folder}` | ${cell(p.purpose)} | '
        '${deps.isEmpty ? 'none' : deps.join(', ')} | $drivers |');
  }
  out
    ..writeln()
    ..writeln(
        'Driver packages are the names matching `${rule.driverName.pattern}`. '
        'Besides them, only '
        '${(rule.allowedImporters.toList()..sort()).map((n) => '`$n`').join(', ')} '
        'may import or depend on one.');
  return out.toString();
}

/// Each `String/bool/int.fromEnvironment('KEY')` in shipped code
/// (`lib/` of every package and app), with the files that read it.
Map<String, Set<String>> definesInCode(Directory root) {
  final out = <String, Set<String>>{};
  final read =
      RegExp(r'''\b(?:String|bool|int)\.fromEnvironment\(\s*['"](\w+)['"]''');
  for (final p in workspacePackages(root)) {
    final lib = Directory('${root.path}/${p.folder}/lib');
    if (!lib.existsSync()) continue;
    for (final f in lib.listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      // Comment lines mention defines without reading them.
      final code = f
          .readAsLinesSync()
          .where((l) => !l.trimLeft().startsWith('//'))
          .join('\n');
      for (final m in read.allMatches(code)) {
        out
            .putIfAbsent(m.group(1)!, () => {})
            .add(f.path.substring(root.path.length + 1));
      }
    }
  }
  return out;
}

/// The keys a dart-defines page documents: the first cell of each table
/// row, when it is a backticked UPPER_CASE name.
Set<String> definesInDoc(String doc) => {
      for (final m in RegExp(r'^\|\s*`([A-Z][A-Z0-9_]*)`', multiLine: true)
          .allMatches(doc))
        m.group(1)!
    };

/// Folders under `docs/` that hold dated records (specs, research, notes
/// about one cart or head unit): history, not current docs, so their paths
/// are not checked.
const kRecordFolders = {
  'specs',
  'research',
  'carts',
  'head-units',
  'controller',
  'quality',
  'superpowers',
  'screens',
  'mockups',
};

/// The Markdown files whose repo paths must exist: every current doc under
/// `docs/` (its top-level pages, `docs/reference/`, `docs/guides/` and any
/// other folder that is not in [kRecordFolders]), AGENTS.md, the root README
/// and every package README.
List<File> checkedDocs(Directory root) {
  final out = <File>[];
  bool isMd(FileSystemEntity f) => f is File && f.path.endsWith('.md');
  final docs = Directory('${root.path}/docs');
  if (docs.existsSync()) {
    for (final e in docs.listSync()) {
      final name = e.uri.pathSegments.where((s) => s.isNotEmpty).last;
      if (isMd(e)) {
        out.add(e as File);
      } else if (e is Directory && !kRecordFolders.contains(name)) {
        out.addAll(e.listSync(recursive: true).where(isMd).cast<File>());
      }
    }
  }

  void addFile(String rel) {
    final f = File('${root.path}/$rel');
    if (f.existsSync()) out.add(f);
  }

  addFile('AGENTS.md');
  addFile('README.md');
  for (final p in workspacePackages(root)) {
    addFile('${p.folder}/README.md');
  }
  out.sort((a, b) => a.path.compareTo(b.path));
  return out;
}

const _pathRoots = ['packages/', 'apps/', 'tools/', 'tool/', 'docs/'];

String _withoutFences(String doc) =>
    doc.replaceAll(RegExp(r'^```.*?^```', multiLine: true, dotAll: true), '');

/// Backticked repo paths in [doc] (outside fenced code blocks), with any
/// `:line` suffix or `#anchor` removed. Globs and placeholders are skipped.
List<String> pathsIn(String doc) {
  final out = <String>[];
  for (final m in RegExp(r'`([^`\n]+)`').allMatches(_withoutFences(doc))) {
    var p = m.group(1)!.trim().split(RegExp(r'\s')).first;
    if (!_pathRoots.any(p.startsWith)) continue;
    if (RegExp(r'[*<>{}$]|\.\.\.').hasMatch(p)) continue;
    p = p.replaceFirst(RegExp(r'#.*$'), '');
    p = p.replaceFirst(RegExp(r'(:\d+(-\d+)?)+$'), '');
    p = p.replaceFirst(RegExp(r'[,.;:)]+$'), '');
    out.add(p);
  }
  return out;
}

/// Local Markdown link targets in [doc] (`[text](target)`, outside fenced
/// code blocks): relative to the file. Web, mail and same-page links are
/// skipped; an `#anchor` is removed.
List<String> linksIn(String doc) {
  final out = <String>[];
  for (final m in RegExp(r'\]\(\s*<?([^)\s>]+)>?(?:\s+"[^"]*")?\s*\)')
      .allMatches(_withoutFences(doc))) {
    var t = m.group(1)!;
    if (RegExp(r'^([a-z][a-z0-9+.-]*:|#)', caseSensitive: false).hasMatch(t)) {
      continue;
    }
    t = t.replaceFirst(RegExp(r'#.*$'), '');
    if (t.isNotEmpty) out.add(Uri.decodeFull(t));
  }
  return out;
}

/// `file: path` for every path in [checkedDocs] that does not exist: a
/// backticked repo path (from the repo root, or from the file's own folder)
/// or a Markdown link (from the file's own folder).
List<String> brokenPaths(Directory root) {
  final out = <String>[];
  bool exists(String path) =>
      FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound;
  for (final f in checkedDocs(root)) {
    final rel = f.path.substring(root.path.length + 1);
    final text = f.readAsStringSync();
    for (final p in pathsIn(text)) {
      if (!exists('${root.path}/$p') && !exists('${f.parent.path}/$p')) {
        out.add('$rel: $p');
      }
    }
    for (final l in linksIn(text)) {
      final target =
          l.startsWith('/') ? '${root.path}$l' : '${f.parent.path}/$l';
      if (!exists(target)) out.add('$rel: link $l');
    }
  }
  return out;
}

/// The keys [src] (one Dart file) writes to the bus: each `Keys.<name>`
/// (or `Keys.accessory(...)` / `Keys.accessorySource(...)`) passed as the
/// key argument of a bus write (`.put(` / `.publish(`: the first) or of a
/// helper in the same file that writes (a member whose body calls one of
/// those, directly or through another helper: the parameter it passes on
/// as the key). A key in another
/// argument (a value, `bus.latest(Keys.x)`) does not count, nor does a
/// call on a `//` comment line. A heuristic over source text, not a
/// parser: it finds writes in the usual shapes, and the test that uses it
/// only needs one written key per namespace and file. [constants] maps
/// `Keys` constant names to keys; the two accessory functions give
/// `accessory.<id>`.
Set<String> writtenKeys(String src, Map<String, String> constants) {
  // Whole-line comments (commented-out calls, doc comments) say nothing.
  src = src
      .split('\n')
      .map((l) => l.trimLeft().startsWith('//') ? '' : l)
      .join('\n');
  // Class members start at two spaces of indent.
  final members = src.split(RegExp(r'\n(?=  [^\s/])'));
  String? nameOf(String member) => RegExp(r'^\s*(?:[\w<>?,\s]+\s)?(\w+)\s*\(')
      .firstMatch(member.split('\n').first)
      ?.group(1);
  // Each writer and the position of its key argument: the bus's own
  // writes take the key first; a helper takes it wherever its parameter
  // that reaches a write's key slot sits (null: the helper writes only
  // fixed keys of its own, so its callers' arguments are not keys).
  final writers = <String, int?>{'put': 0, 'publish': 0};
  Iterable<RegExpMatch> callsIn(String body) =>
      RegExp('(?:^|[^\\w])(${writers.keys.join('|')})\\(', multiLine: true)
          .allMatches(body);
  List<String> paramsOf(String member) {
    final open = member.indexOf('(');
    return [
      for (final p in _arguments(member, open))
        RegExp(r'(\w+)\s*(?:=[^,]*)?[\]\}]?\s*$')
                .firstMatch(p.replaceAll(RegExp(r'[\[\]{}]'), '').trim())
                ?.group(1) ??
            ''
    ];
  }

  var grew = true;
  while (grew) {
    grew = false;
    for (final m in members) {
      final n = nameOf(m);
      if (n == null || writers.containsKey(n)) continue;
      final open = m.indexOf('(');
      final params = paramsOf(m);
      final body = m.substring(open);
      int? keyAt;
      var writes = false;
      for (final c in callsIn(body)) {
        final at = writers[c.group(1)];
        writes = true;
        if (at == null) continue;
        final args = _arguments(body, c.end - 1);
        if (at >= args.length) continue;
        final i = params.indexOf(args[at].trim());
        if (i >= 0) keyAt = i;
      }
      if (writes) {
        writers[n] = keyAt;
        grew = true;
      }
    }
  }
  final out = <String>{};
  for (final m in callsIn(src)) {
    // Skip a helper's own declaration (`void _put(String key, ...)`).
    final before = src.substring(0, m.start + 1).split('\n').last.trim();
    if (RegExp(r'^(?:[\w<>?]+\s+)+$').hasMatch(before) &&
        !before.endsWith('=>')) {
      continue;
    }
    final at = writers[m.group(1)];
    if (at == null) continue;
    final args = _arguments(src, m.end - 1);
    if (at >= args.length) continue;
    final a = args[at].trim();
    final k = RegExp(r'^Keys\.(\w+)$').firstMatch(a);
    if (k != null && constants[k.group(1)] != null) {
      out.add(constants[k.group(1)]!);
    }
    final f = RegExp(r'^Keys\.(accessory|accessorySource)\(').firstMatch(a);
    if (f != null) out.add('accessory.<id>');
  }
  return out;
}

/// The top-level arguments of the call whose `(` is at [open].
List<String> _arguments(String src, int open) {
  final args = <String>[];
  var depth = 0;
  var start = open + 1;
  String? quote;
  for (var i = open; i < src.length; i++) {
    final c = src[i];
    if (quote != null) {
      if (c == quote && src[i - 1] != r'\') quote = null;
      continue;
    }
    if (c == "'" || c == '"') {
      quote = c;
    } else if (c == '(' || c == '[' || c == '{') {
      depth++;
    } else if (c == ')' || c == ']' || c == '}') {
      depth--;
      if (depth == 0) {
        args.add(src.substring(start, i));
        return args;
      }
    } else if (c == ',' && depth == 1) {
      args.add(src.substring(start, i));
      start = i + 1;
    }
  }
  return args;
}

/// `Keys` constant name -> key, read from the registry source.
Map<String, String> keyConstants(String keysSource) => {
      for (final m
          in RegExp(r"static const (\w+) = '([\w.]+)';").allMatches(keysSource))
        m.group(1)!: m.group(2)!
    };
