// Rewrites the generated blocks in docs/reference from the code.
//
//   cd packages/repo_docs && dart run tool/gen_docs.dart
//
// Only the text between `<!-- generated: NAME -->` and `<!-- /generated -->`
// changes; test/reference_docs_test.dart fails until this has been run.
import 'dart:io';

import 'package:repo_docs/repo_docs.dart';

void main() {
  final root = findRepoRoot();
  final changed = regenerate(root);
  for (final e in changed.entries) {
    File('${root.path}/${e.key}').writeAsStringSync(e.value);
    stdout.writeln('updated ${e.key}');
  }
  if (changed.isEmpty) stdout.writeln('docs/reference is up to date');
}
