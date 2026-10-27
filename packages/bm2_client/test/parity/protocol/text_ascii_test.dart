// Parity fixture from BattleMesh 2.0 (BM2): battlemesh2/app/test/protocol/text_ascii_test.dart
// at commit c63d0f1. Kept as close to the original as the port allows, so
// drift from BM2 shows up as a failing test here.
/// Smart-punctuation → ASCII folding (lib/protocol/text_ascii.dart).
///
/// The bug this pins: iOS rewrites a typed `'` into a curly `'` (U+2019),
/// which the mesh's 7-bit e-ink font renders as a blank — "let's rage" landed
/// on the glass as "let s rage". These lock the lossless revert.
library;

import 'package:bm2_client/protocol/text_ascii.dart';
import 'package:test/test.dart';

void main() {
  group('normalizeSmartPunctuation', () {
    test('the reported bug: curly apostrophe folds to straight', () {
      expect(normalizeSmartPunctuation('let’s rage'), "let's rage");
    });

    test('both single-quote curls fold', () {
      expect(normalizeSmartPunctuation('‘hi’'), "'hi'");
    });

    test('curly double quotes fold', () {
      expect(normalizeSmartPunctuation('“ok”'), '"ok"');
    });

    test('en and em dashes fold to hyphen', () {
      expect(normalizeSmartPunctuation('a–b—c'), 'a-b-c');
    });

    test('ellipsis expands to three dots', () {
      expect(normalizeSmartPunctuation('wait…'), 'wait...');
    });

    test('non-breaking space folds to a normal space', () {
      expect(normalizeSmartPunctuation('a b'), 'a b');
    });

    test('plain ASCII is byte-for-byte unchanged', () {
      const s = "it's a -- test... \"quote\" 42";
      expect(normalizeSmartPunctuation(s), s);
    });

    test('genuine non-ASCII the user meant is left intact', () {
      // Emoji and accents are a wire-budget concern, not ours to mangle.
      expect(normalizeSmartPunctuation('café \u{1F600}'), 'café \u{1F600}');
    });

    test('empty string', () {
      expect(normalizeSmartPunctuation(''), '');
    });
  });
}
