#!/usr/bin/env bash
# One-command quality gate for the whole repo: formatting, static analysis
# and tests for apps/cart_dash and every package under packages/.
#
#   tools/check.sh              format check + analyze + tests
#   tools/check.sh --no-test    format check + analyze only (fast)
#   tools/check.sh --fix        apply `dart format` first, then check
#   tools/check.sh cart_core    limit to the named packages (or cart_dash)
#
# Exits non-zero if any step fails, after running every step, and prints a
# summary at the end. See docs/quality/README.md.
set -o pipefail

# The pixel goldens (tides, clocks, dates) were drawn in this zone; CI
# runners default to UTC, which shifts every local time on screen.
export TZ=America/New_York

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

run_tests=1
fix=0
only=()
for arg in "$@"; do
  case "$arg" in
    --no-test) run_tests=0 ;;
    --fix) fix=1 ;;
    -h | --help)
      sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    -*)
      echo "unknown option: $arg" >&2
      exit 2
      ;;
    *) only+=("$arg") ;;
  esac
done

pkgs=()
for dir in packages/* apps/cart_dash; do
  [[ -f "$dir/pubspec.yaml" ]] || continue
  if ((${#only[@]})); then
    name="$(basename "$dir")"
    [[ " ${only[*]} " == *" $name "* ]] || continue
  fi
  pkgs+=("$dir")
done
if ((${#pkgs[@]} == 0)); then
  echo "no packages match: ${only[*]}" >&2
  exit 2
fi

failures=()
step() { # step <label> <command...>
  local label="$1"
  shift
  echo
  echo "==> $label"
  if ! "$@"; then
    failures+=("$label")
  fi
}

uses_flutter() { grep -q 'sdk: flutter' "$1/pubspec.yaml"; }

# 0. Resolve dependencies once per checkout, before formatting: dart format
#    takes each file's language version from its package's resolved
#    package_config, so on a fresh checkout it would otherwise format with
#    a different style.
for dir in "${pkgs[@]}"; do
  if [[ ! -f "$dir/.dart_tool/package_config.json" ]]; then
    if uses_flutter "$dir"; then
      (cd "$dir" && flutter pub get >/dev/null) || failures+=("pub get $dir")
    else
      (cd "$dir" && dart pub get >/dev/null) || failures+=("pub get $dir")
    fi
  fi
done

# 1. Formatting (dart format; the language version in each pubspec picks
#    the style).
if ((fix)); then
  dart format "${pkgs[@]}" >/dev/null
fi
step "format" dart format --output=none --set-exit-if-changed "${pkgs[@]}"

for dir in "${pkgs[@]}"; do
  # 2. Static analysis; infos fail the build too.
  if uses_flutter "$dir"; then
    step "analyze $dir" bash -c "cd '$dir' && flutter analyze --no-pub"
  else
    step "analyze $dir" bash -c "cd '$dir' && dart analyze --fatal-infos"
  fi

  # 3. Tests.
  if ((run_tests)) && [[ -d "$dir/test" ]]; then
    if uses_flutter "$dir"; then
      step "test $dir" bash -c "cd '$dir' && flutter test --no-pub"
    else
      step "test $dir" bash -c "cd '$dir' && dart test"
    fi
  fi
done

echo
if ((${#failures[@]})); then
  echo "FAILED (${#failures[@]}):"
  printf '  - %s\n' "${failures[@]}"
  exit 1
fi
echo "All checks passed."
