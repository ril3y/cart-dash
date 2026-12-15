/// Generated blocks in a Markdown file:
///
/// ```
/// <!-- generated: NAME -->
/// ...
/// <!-- /generated -->
/// ```
///
/// Only the text between the two markers is replaced; everything else in
/// the file is hand-written and kept as it is.
library;

String _open(String name) => '<!-- generated: $name -->';
const _close = '<!-- /generated -->';

/// [doc] with block [name]'s body replaced by [body]. Throws
/// [FormatException] when the block is missing or not closed, so a page
/// that lost its markers fails loudly instead of being left stale.
String replaceGenerated(String doc, String name, String body) {
  final open = _open(name);
  final start = doc.indexOf(open);
  if (start < 0) throw FormatException('no "$open" marker');
  if (doc.indexOf(open, start + open.length) >= 0) {
    throw FormatException('"$open" appears twice');
  }
  final bodyStart = start + open.length;
  final end = doc.indexOf(_close, bodyStart);
  if (end < 0) throw FormatException('"$open" is not closed by "$_close"');
  final text = body.endsWith('\n') ? body : '$body\n';
  return '${doc.substring(0, bodyStart)}\n$text${doc.substring(end)}';
}

/// Block [name]'s current body in [doc] (null when there is none).
String? generatedBody(String doc, String name) {
  final open = _open(name);
  final start = doc.indexOf(open);
  if (start < 0) return null;
  final end = doc.indexOf(_close, start);
  if (end < 0) return null;
  return doc.substring(start + open.length, end);
}
