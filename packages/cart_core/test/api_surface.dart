// Walks a library's public API with the analyzer element model and reports
// every place where a type declared in a driver package (lester_*, excar_*,
// serial_link*, bm2_*) would reach the caller: return types, field / getter types,
// typedefs, supertypes, and the arguments a public callback receives.
// Parameter types are inputs (cart_core may be *given* a driver object) and
// are allowed.
import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';

final _driverLib =
    RegExp(r'^package:(lester_\w*|excar_\w*|serial_link\w*|bm2_\w*)/');

AnalysisContextCollection? _collection;

AnalysisContextCollection _contexts() => _collection ??=
    AnalysisContextCollection(includedPaths: [Directory.current.path]);

/// Driver types that leak out of the public API of [libraryPath]
/// (absolute or relative to the package root), as `Member: Type (from uri)`.
Future<List<String>> driverLeaks(String libraryPath) async {
  final path = File(libraryPath).absolute.path;
  final ctx = _contexts().contextFor(path);
  final r = await ctx.currentSession.getResolvedLibrary(path);
  if (r is! ResolvedLibraryResult) {
    throw StateError('cannot resolve $path: $r');
  }
  final out = <String>{};
  final seen = <Element>{};
  late void Function(Element e, String name) reach;

  void type(DartType t, String where, {required bool output}) {
    final alias = t.alias;
    if (alias != null && output) {
      _check(alias.element.library.uri, alias.element.name, where, out);
    }
    if (output) {
      final e = t.element;
      if (e != null && e.library != null) {
        _check(e.library!.uri, e.name, where, out);
      }
    }
    switch (t) {
      case InterfaceType():
        // A non-driver type that is handed out exposes its own public
        // members too (e.g. a cart_core class with a driver-typed field),
        // whether or not the library exports it by name.
        final lib = t.element.library.uri.toString();
        if (output && lib.startsWith('package:') && !_driverLib.hasMatch(lib)) {
          reach(t.element, t.element.name ?? '?');
        }
        for (final a in t.typeArguments) {
          type(a, where, output: output);
        }
      case FunctionType():
        type(t.returnType, where, output: output);
        for (final p in t.formalParameters) {
          type(p.type, '$where(${p.name})', output: !output);
        }
      case RecordType():
        for (final f in t.positionalFields) {
          type(f.type, where, output: output);
        }
        for (final f in t.namedFields) {
          type(f.type, '$where.${f.name}', output: output);
        }
      default:
        break;
    }
  }

  void executable(ExecutableElement e, String where) {
    type(e.returnType, where, output: true);
    for (final p in e.formalParameters) {
      type(p.type, '$where(${p.name})', output: false);
    }
  }

  bool public(Element e) => !(e.name ?? '_').startsWith('_');

  void element(Element e, String name) {
    if (!seen.add(e)) return;
    switch (e) {
      case InterfaceElement():
        for (final s in e.allSupertypes) {
          type(s, '$name extends', output: true);
        }
        for (final f in e.fields.where(public)) {
          type(f.type, '$name.${f.name}', output: true);
        }
        for (final g in e.getters.where(public)) {
          type(g.returnType, '$name.${g.name}', output: true);
        }
        for (final m in e.methods.where(public)) {
          executable(m, '$name.${m.name}');
        }
        for (final s in e.setters.where(public)) {
          executable(s, '$name.${s.name}=');
        }
        for (final c in e.constructors.where(public)) {
          executable(c, '$name.${c.name ?? 'new'}');
        }
      case ExtensionElement():
        for (final g in e.getters.where(public)) {
          type(g.returnType, '$name.${g.name}', output: true);
        }
        for (final m in e.methods.where(public)) {
          executable(m, '$name.${m.name}');
        }
      case TypeAliasElement():
        type(e.aliasedType, name, output: true);
      case ExecutableElement():
        executable(e, name);
      case VariableElement():
        type(e.type, name, output: true);
      default:
        break;
    }
  }

  reach = element;
  r.element.exportNamespace.definedNames2.forEach((name, e) {
    if (!name.startsWith('_')) element(e, name);
  });
  return out.toList()..sort();
}

void _check(Uri uri, String? typeName, String where, Set<String> out) {
  if (_driverLib.hasMatch(uri.toString())) {
    out.add('$where: $typeName (from $uri)');
  }
}
