#!/bin/sh
# Builds Cart Dash for macOS and opens it as an app, on real cart data:
# controller through tools/excar_tcp_bridge.py, charger over Bluetooth.
#
# Why not `flutter run`: launched from a terminal, macOS charges the
# Bluetooth permission to the terminal, which has no Bluetooth usage
# string, and kills the app on its first scan. `open` makes Cart Dash the
# responsible app, so macOS asks for Bluetooth in its name.
#
# Start the bridge first (key fully on), in another terminal:
#   /Volumes/External/projects/binextool/bintelli-excar/.venv/bin/python \
#       tools/excar_tcp_bridge.py --port /dev/cu.usbserial-CCC0GAUG
#
# Usage: tools/run_mac_live.sh [log file]   (default /tmp/cart-dash.log)
# A source choice saved in Settings › Sources wins over these defaults.
set -e
cd "$(dirname "$0")/../apps/cart_dash"
log="${1:-/tmp/cart-dash.log}"
flutter build macos --debug \
  --dart-define=EXCAR_SOURCE=bridge --dart-define=CHARGER_SOURCE=live
pkill -f "Cart Dash.app/Contents/MacOS" 2>/dev/null && sleep 2 || true
: > "$log"
open --stdout "$log" --stderr "$log" "build/macos/Build/Products/Debug/Cart Dash.app"
echo "Cart Dash running; log: $log"
