// Ported from BattleMesh 2.0 (BM2): battlemesh2/app/lib/protocol/text_ascii.dart
// at commit c63d0f1 (read-only port for Cart Dash; see
// packages/bm2_client/README.md for what changed and why).
/// Smart-punctuation → ASCII normalization for outbound message bodies.
///
/// LAYER 1 — pure Dart, no Flutter/plugin/DB imports (plan §3 hard rule).
///
/// WHY THIS EXISTS. iOS "smart punctuation" silently rewrites characters the
/// user TYPED as ASCII into their typographic Unicode cousins: a straight
/// apostrophe `'` (U+0027) becomes a curly `'` (U+2019), `"` becomes `"`/`"`,
/// `--` becomes an em dash `—`, `...` becomes `…`. Those all encode as
/// multi-byte UTF-8 sequences whose every byte is > 0x7E.
///
/// The mesh's display surfaces are 7-bit ASCII: the MeshPocket e-ink font
/// (`features/display/drivers/EinkFont.h`) covers only 0x20..0x7E and renders
/// anything else as a BLANK, and `features/dm/DmSerialCallback.cpp` flattens
/// non-ASCII to `.`. So a curly quote arrives on the glass as a gap — the
/// "let's rage → let s rage" bug reported from the bench.
///
/// THE RULE: revert ONLY substitutions where the user typed an ASCII
/// character and the keyboard swapped it. That mapping is lossless and
/// unambiguous. We deliberately do NOT touch genuine non-ASCII the user
/// entered on purpose (emoji, accented letters) — that is a separate
/// wire-budget concern the store's byte cap already owns, and mangling it
/// here would be a surprise, not a fix.
library;

/// The one-to-one smart→ASCII substitutions. Single-codepoint replacements
/// only; multi-char expansions (ellipsis) are handled below.
const Map<String, String> _smartToAscii = {
  // Single quotes / apostrophes.
  '‘': "'", // ' left single
  '’': "'", // ' right single (the apostrophe iOS injects into "let's")
  '‚': "'", // ‚ single low-9
  '‛': "'", // ‛ single high-reversed-9
  '′': "'", // ′ prime
  // Double quotes.
  '“': '"', // " left double
  '”': '"', // " right double
  '„': '"', // „ double low-9
  '″': '"', // ″ double prime
  // Dashes / minus.
  '‐': '-', // ‐ hyphen
  '‑': '-', // ‑ non-breaking hyphen
  '‒': '-', // ‒ figure dash
  '–': '-', // – en dash
  '—': '-', // — em dash
  '―': '-', // ― horizontal bar
  '−': '-', // − minus sign
  // Spaces.
  ' ': ' ', // NBSP
  ' ': ' ', // figure space
  ' ': ' ', // narrow NBSP
};

/// Multi-character expansions, applied before the single-codepoint pass.
const Map<String, String> _smartToAsciiMulti = {
  '…': '...', // … horizontal ellipsis
};

/// Returns [text] with keyboard smart-punctuation folded back to the ASCII the
/// user meant. Everything else is left byte-for-byte intact.
String normalizeSmartPunctuation(String text) {
  var out = text;
  _smartToAsciiMulti.forEach((from, to) {
    if (out.contains(from)) out = out.replaceAll(from, to);
  });
  _smartToAscii.forEach((from, to) {
    if (out.contains(from)) out = out.replaceAll(from, to);
  });
  return out;
}
