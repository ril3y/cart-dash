# Build-time options (`--dart-define`)

Every `--dart-define` the shipped code reads. Pass them to `flutter run` or
`flutter build`, e.g. `flutter run -d macos --dart-define=EXCAR_SOURCE=bridge`
(`tools/run_mac_live.sh` does exactly that for the Mac bench).

`packages/repo_docs/test/reference_docs_test.dart` fails when the code reads
a define this table does not list, or the table lists one the code no longer
reads. The defaults and meanings are hand-written; the "Read in" file is
where to check them.

## Data sources

The four source defines are read together by `SourceConfig.fromEnvironment`
(`packages/cart_core/lib/src/source_mode.dart`). An unset or empty value
falls back to the head unit's default: live controller, live charger and
live relay box on a QF unit (the wired cart), simulators and no relay box
everywhere else (`HeadUnit.defaultSources` in
`apps/cart_dash/lib/src/head_unit/head_unit.dart`). A source choice saved in
Settings › Data sources is used instead of all of these
(`Settings.sourcesOver` in `apps/cart_dash/lib/src/settings.dart`).

| Define | Type | Unset | What it does | Read in |
|---|---|---|---|---|
| `EXCAR_SOURCE` | text | head unit default | The motor controller: `sim`, `bridge` (also `tcp`: the TCP bridge `tools/excar_tcp_bridge.py`) or `live` (the FTDI cable on the head unit's USB). `replay` parses but the app does not run it: the controller stays idle. Any other value stops the app at startup with a `FormatException`. | `apps/cart_dash/lib/main.dart` |
| `CHARGER_SOURCE` | text | head unit default | The charger: `sim` or `live` (the Lester charger over Bluetooth). `bridge`/`tcp` and `replay` parse but are not wired: the charger stays idle. | `apps/cart_dash/lib/main.dart` |
| `SIM_SCENARIO` | text | `drive` | What the simulators play: `drive` (a scripted 60 s drive, charger unplugged) or `charging` (parked, charger charging). | `apps/cart_dash/lib/main.dart` |
| `RELAY_SOURCE` | text | head unit default | The relay box: `off` (none; Lighting uses the head unit's light input only), `sim` (a scripted six-relay box) or `live` (the box on the head unit's USB). | `apps/cart_dash/lib/main.dart` |
| `EXCAR_BRIDGE` | text | `127.0.0.1:5331` | Where the controller bridge listens, as `host:port` or just `host`. Used only with `EXCAR_SOURCE=bridge`. | `apps/cart_dash/lib/main.dart` |

These flags select the operating mode of fitted devices. An absent device
remains absent, and a fitted device whose mode or transport is unavailable
is reported in a setup notice. Other devices continue in their selected
modes. If backend construction itself unexpectedly fails, the app retries
with the configured controller in its selected mode and controller writes
disabled. The charger, monitor and relay are omitted from that retry.

A data-source choice saved before the relay box existed has no relay
entry and takes the relay mode from these defines
(`Settings.sourcesOver`).

## Other options

| Define | Type | Unset | What it does | Read in |
|---|---|---|---|---|
| `GPS_SOURCE` | text | live when the head unit has a GPS receiver | `live` uses the head unit's receiver. Another source mode (`sim`, `replay`, `bridge` or its alias `tcp`) does not: then a simulated controller brings a simulated demo loop, and with a real controller there is no position (`gps.fix` false). Any other value stops the app at startup. | `apps/cart_dash/lib/main.dart` |
| `HEAD_UNIT` | text | detected | Developer override of head unit detection, on Android only: `qf`, `generic-android` or `mac-dev`. An unknown id is logged and detection is used. Never offered in the UI. | `apps/cart_dash/lib/src/head_unit/resolver.dart` |
| `DIM_DELAY_SECONDS` | number | `0` (the owner's delay from Settings) | Developer only: dim the screen after this many idle seconds, and show the screen saver the same time later, whatever Settings says. | `apps/cart_dash/lib/src/display/idle_dim.dart` |

## Controller writes (off unless you build them in)

The default build cannot send any write to the motor controller. The policy
is section 10 of `docs/specs/2026-11-26-drive-modes.md`.

| Define | Type | Unset | What it does | Read in |
|---|---|---|---|---|
| `CARTDASH_CONTROLLER_WRITES` | true/false | `false` | Builds in the reviewed tuning writes (drive modes; with `CARTDASH_PROBE_TEST`, also the probe and pedal offset) (RAM only, to the parameters in `kTuningTargets`, `packages/excar_protocol/lib/src/tuning_write.dart`). | `apps/cart_dash/lib/src/controller/controller_writes.dart` |
| `CARTDASH_PROBE_TEST` | true/false | `false` | Builds in the operator command file (`probe_command_file.dart`): the parked-test probe (drive-modes section 13) and the pedal offset (section 14). Both need `CARTDASH_CONTROLLER_WRITES=true` too; drive modes from the Controller app need only that one. | `apps/cart_dash/lib/src/controller/controller_writes.dart` |
