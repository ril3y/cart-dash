# Code quality

## One command

```
tools/check.sh             # format check, analyze, tests: every package
tools/check.sh --no-test   # format check and analyze only (seconds)
tools/check.sh --fix       # apply dart format first
tools/check.sh cart_core cart_dash   # just these packages
```

It runs, for `apps/cart_dash` and each package under `packages/`:

1. `dart format --set-exit-if-changed` (the whole repo is formatted; the
   language version in each pubspec picks the style).
2. `flutter analyze` (Flutter packages) or `dart analyze --fatal-infos`.
   Any issue, info level included, fails the check.
3. `flutter test` or `dart test`.

Every step runs even when an earlier one fails; the summary at the end lists
what failed and the exit code is non-zero. Missing `.dart_tool/` triggers a
`pub get` first.

## Lint rules

`analysis_options.yaml` at the repo root is the shared baseline. Each
package's own `analysis_options.yaml` includes its recommended set
(`package:lints/recommended.yaml`, or `package:flutter_lints/flutter.yaml`
for Flutter packages) and then the root file, so a rule change happens in
one place. The root file:

- turns on `strict-casts`, `strict-inference` and `strict-raw-types`;
- adds rules for async hygiene (`unawaited_futures`, `discarded_futures`,
  `cancel_subscriptions`, `close_sinks`, ...), types (`avoid_dynamic_calls`,
  `always_declare_return_types`, ...), immutability (`prefer_final_locals`,
  the `prefer_const_*` family) and clarity (`directives_ordering`,
  `prefer_single_quotes`, ...);
- lists the rules it deliberately leaves off, each with the reason.

The package files also carry an `analyzer: exclude:` block (`build/**`, and
`android/**`, `macos/**` for the app). Keep it: the flutter tool rewrites the
file to add it whenever it is missing.

### Suppressing a lint

Fix the code if you can. When the lint is wrong for that line, suppress just
that line and say why:

```dart
// ignore: no_adjacent_strings_in_list -- one message, two lines.
```

or a comment line above the `// ignore:` line. No bare `ignore_for_file`.

Fire-and-forget futures are written `unawaited(f())` (from `dart:async`),
which is what `discarded_futures` and `unawaited_futures` ask for.

## Android (Kotlin)

The Kotlin sources under `apps/cart_dash/android` are not covered by
`tools/check.sh`; build the APK to see compiler warnings:

```
cd apps/cart_dash && flutter build apk --config-only
cd android && ./gradlew assembleRelease -Ptarget-platform=android-arm64 \
  -x lintVitalAnalyzeRelease -x lintVitalReportRelease -x lintVitalRelease
```

(with `JAVA_HOME` pointing at a JDK 17 or 21).
