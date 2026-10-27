#!/usr/bin/env bash
# Line coverage for the app and every package, with a Markdown summary.
#
# Usage: tools/coverage.sh [name ...]
#   name: cart_dash or a directory under packages/ (default: all of them)
#
# Writes, under coverage/ at the repo root (git-ignored):
#   lcov/<name>.info   one lcov report per package
#   summary.md         per-package table, then a per-file table per package
#   summary.json       the same numbers for scripts
#   html/              genhtml report, only when lcov's genhtml is installed
#
# Pure-Dart packages run `dart test --coverage-path`; Flutter ones (and the
# app) `flutter test --coverage`. A package without a test/ directory gets
# no report and shows as "no tests". The script carries on past failing
# tests (coverage is still written) and exits non-zero if any run failed.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/coverage"
mkdir -p "$OUT/lcov"

if [ "$#" -gt 0 ]; then
  names=("$@")
else
  names=(cart_dash)
  for d in "$ROOT"/packages/*/; do names+=("$(basename "$d")"); done
fi

dir_of() {
  if [ "$1" = cart_dash ]; then echo "$ROOT/apps/cart_dash"
  else echo "$ROOT/packages/$1"; fi
}

failed=()
specs=()
for name in "${names[@]}"; do
  dir="$(dir_of "$name")"
  info="$OUT/lcov/$name.info"
  rm -f "$info"
  specs+=("$name=$dir=$info")
  if [ ! -d "$dir/test" ]; then
    echo "== $name: no test/ directory" >&2
    continue
  fi
  echo "== $name" >&2
  if grep -qE '^\s+sdk:\s*flutter' "$dir/pubspec.yaml"; then
    (cd "$dir" && flutter test --coverage --reporter=failures-only >&2)
    status=$?
    [ -f "$dir/coverage/lcov.info" ] && cp "$dir/coverage/lcov.info" "$info"
  else
    (cd "$dir" && dart pub get >/dev/null &&
      dart test --coverage-path="$info" --reporter=failures-only >&2)
    status=$?
  fi
  [ "$status" -ne 0 ] && failed+=("$name")
done

{
  echo "# Coverage ($(date '+%Y-%m-%d %H:%M'))"
  echo
  python3 "$ROOT/tools/lcov_summary.py" --files --json "$OUT/summary.json" \
    "${specs[@]}"
} > "$OUT/summary.md"

if command -v genhtml >/dev/null; then
  genhtml -q -o "$OUT/html" "$OUT"/lcov/*.info >/dev/null 2>&1 &&
    echo "html: $OUT/html/index.html" >&2
fi

sed -n '1,/^### /p' "$OUT/summary.md" | sed '$d'
echo "full summary: $OUT/summary.md" >&2
if [ "${#failed[@]}" -gt 0 ]; then
  echo "tests failed in: ${failed[*]}" >&2
  exit 1
fi
