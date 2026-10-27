import 'dart:async';

import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:media_source/media_source.dart';

import '../apps/weather_app.dart' show kWeatherAppId;
import '../bus_model.dart';
import '../control/notice_dot.dart';
import '../dash_controller.dart';
import '../faults/expected_alarms.dart';
import '../time/wall_clock.dart';
import '../weather/weather_alerts.dart';
import 'top_bar_stats.dart';

/// 56 px status bar: the drive telltales first ([DriveTelltales]: the
/// circled gear letter, the red parking brake, the brake pedal and the
/// headlights; here, not on the stage, so they serve Home and focused apps
/// alike and the stage stays narrow), then
/// the owner's pinned figures (Settings › Top bar, up to [kTopBarMax], each
/// stepping aside while a pane or widget showing it is open), the wordmark
/// in the middle, then one alert slot (only while a fault or alarm
/// is active; tap -> Settings > Faults; a weather watch or warning adds its
/// own icon there, tap -> Weather), link icons only while a link is
/// down, apps' status widgets, Bluetooth, the battery glyph (the SOC number
/// lives on the arch or in the cluster; it moved here, beside the clock,
/// to leave the figures their room) and the clock. The SIM/REPLAY
/// marker is a faint dev note. Figures that do not fit beside the
/// wordmark (a long cart name) drop whole, from the end.
///
/// On screen while driving: every text is 24 px; the wordmark and the dev
/// marker are not glance content and fade out while moving.
class StatusBar extends StatelessWidget {
  const StatusBar({super.key});

  static const double height = 56;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final bus = context.bus;
    final dash = context.dash;
    final moving = bus.moving;
    final soc = bus.displaySoc;
    final charging = bus.flag(Keys.chargerCharging) ?? false;
    final stats = [
      for (final id in dash.settings.topBar)
        if (kTopBarStatsById[id] case final s? when !s.shownElsewhere(dash)) s
    ];
    return SizedBox(
      height: height,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        child: Row(children: [
          Expanded(
            child: Row(children: [
              const DriveTelltales(),
              const SizedBox(width: 20),
              // One run, StatusBar.height tall: what wraps is clipped away,
              // and nothing runs into the wordmark.
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(right: 16),
                  child: Wrap(
                    spacing: 18,
                    runSpacing: height,
                    clipBehavior: Clip.hardEdge,
                    children: [
                      for (final s in stats)
                        SizedBox(
                            height: height,
                            child:
                                Center(widthFactor: 1, child: TopBarFigure(s))),
                      SizedBox(
                        height: height,
                        child: Center(
                          widthFactor: 1,
                          child: _Fade(
                              visible: !moving,
                              child: _DevMarker(dash.backend.config)),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ]),
          ),
          _Fade(
            visible: !moving,
            child: Text(
                (dash.settings.cartName ?? dash.profile.wordmark).toUpperCase(),
                key: const Key('status.wordmark'),
                style: context.type.caption.copyWith(
                    color: p.text,
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 6)),
          ),
          Expanded(
            child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              // Settings shows the faults itself, Weather its alerts.
              _Alert(
                  faults: dash.currentApp != kSettingsAppId,
                  weather: dash.currentApp != kWeatherAppId),
              ..._linkIcons(context, bus),
              for (final a in dash.registry.enabled)
                if (a.status != null && !_onScreen(dash, a.id))
                  if (a.status!(context) case final w?)
                    KeyedSubtree(key: Key('status.app.${a.id}'), child: w),
              const SizedBox(width: 6),
              _Bluetooth(media: dash.media),
              const SizedBox(width: 20),
              BatteryGlyph(
                  key: const Key('status.battery'),
                  level: soc.value,
                  charging: charging,
                  color: soc.stale ? p.textFaint : null),
              const SizedBox(width: 20),
              const NoticeDot(), // Control Center: unseen-notices badge.
              _Clock(now: dash.now),
            ]),
          ),
        ]),
      ),
    );
  }

  /// An app's status widget hides while the app itself is on screen (its
  /// pane, or Home with one of its widgets).
  static bool _onScreen(DashController dash, String id) =>
      dash.currentApp == id ||
      (dash.currentApp == kHomeAppId &&
          dash.homeLayout.visible.any((w) => w.app.id == id));

  static List<Widget> _linkIcons(BuildContext context, BusModel bus) {
    final p = context.palette;
    final out = <Widget>[];
    void add(String key, IconData icon, String label, Color color) {
      out.add(Padding(
        padding: const EdgeInsets.only(left: 14),
        child: Tooltip(
          message: label,
          child: Semantics(
            label: label,
            child: Icon(icon, key: Key(key), size: 26, color: color),
          ),
        ),
      ));
    }

    // Charger link: nothing while it is ready.
    if (bus.flag(Keys.chargerOtherClient) ?? false) {
      add('status.charger', Icons.phonelink_ring_rounded, 'Charger: phone',
          p.warn);
    } else {
      switch (bus.text(Keys.chargerLink)) {
        case 'ready':
          break;
        case 'connecting' || 'reconnecting':
          add('status.charger', Icons.power_rounded, 'Charger connecting',
              p.textFaint);
        case 'released':
          add('status.charger', Icons.power_off_rounded, 'Charger released',
              p.textDim);
        default:
          add('status.charger', Icons.power_off_rounded, 'No charger',
              p.textFaint);
      }
    }
    // Controller link: nothing while connected.
    switch (bus.text(Keys.ctrlLink)) {
      case 'connected':
        break;
      case 'connecting':
        add('status.controller', Icons.sync_rounded, 'Controller connecting',
            p.textFaint);
      case 'lost':
        add('status.controller', Icons.link_off_rounded, 'Controller lost',
            p.warn);
      case 'off':
        add('status.controller', Icons.key_off_rounded, 'Key off', p.textDim);
      default:
        add('status.controller', Icons.link_off_rounded, 'No controller',
            p.textFaint);
    }
    return out;
  }
}

/// The gear letter in its circle, then only while on: the parking brake
/// (red), the brake pedal and the headlights. The brakes show only while
/// fresh and only when the active input map has checked that input on a
/// real cart (`ctrl.inputs_verified`): unknown, stale, unverified or not
/// sensed shows nothing. The headlight icon steps aside while the Lighting
/// pane (whose switch shows it) is open.
class DriveTelltales extends StatelessWidget {
  const DriveTelltales({super.key});

  /// The gear circle: as large as the bar allows.
  static const double gearSize = 46;
  static const double iconSize = 34;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final bus = context.bus;
    final dash = context.dash;
    final verified = bus.list(Keys.ctrlInputsVerified);
    bool telltale(String key, String input) =>
        verified.contains(input) && (bus.flag(key) ?? false) && !bus.stale(key);
    final park = telltale(Keys.parkBrake, 'park_brake');
    final pedal = telltale(Keys.brakePedal, 'brake_pedal');
    final lamp = (bus.flag(Keys.bodyLights) ?? false) &&
        dash.currentApp != 'builtin.lighting';
    return Row(mainAxisSize: MainAxisSize.min, children: [
      GearCircle(
          key: const Key('status.gear'),
          size: gearSize,
          gear: bus.text(Keys.gear),
          stale: bus.stale(Keys.gear)),
      if (park) ...[
        const SizedBox(width: 14),
        ParkingBrakeIcon(
            key: const Key('status.park_brake'),
            size: iconSize,
            color: p.fault,
            label: 'Parking brake'),
      ],
      if (pedal) ...[
        const SizedBox(width: 14),
        const BrakeIcon(
            key: Key('status.brake'), size: iconSize, label: 'Brake on'),
      ],
      if (lamp) ...[
        const SizedBox(width: 14),
        const HeadlampIcon(
            key: Key('status.headlights'),
            size: iconSize,
            label: 'Headlights on'),
      ],
    ]);
  }
}

class _Fade extends StatelessWidget {
  const _Fade({required this.visible, required this.child});
  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
        duration: const Duration(milliseconds: 300),
        child: visible ? child : const SizedBox.shrink(),
      );
}

/// The one alert slot: red for a fault, amber for alarms only, and a
/// weather watch or warning as its own icon beside them ([statusAlerts]:
/// a fault keeps the slot's colour, the weather icon goes quiet).
class _Alert extends StatelessWidget {
  const _Alert({required this.faults, required this.weather});

  /// Show faults and alarms (not on Settings, which lists them).
  final bool faults;

  /// Show the weather alert (not on Weather, which lists them).
  final bool weather;

  @override
  Widget build(BuildContext context) {
    final bus = context.bus;
    final n = faults ? bus.list(Keys.faultCodes).length : 0;
    // Alarms expected right now (e.g. over-voltage cutback while charging)
    // stay in Faults but don't raise the alert. The fault table that names
    // them loads after start, hence the listener.
    final dash = context.dashRead;
    final log = dash.faultLog;
    final w = dash.weather;
    return ListenableBuilder(
      listenable: Listenable.merge([log, w]),
      builder: (context, _) {
        final alarms = faults ? unexpectedAlarms(bus, log.catalog).length : 0;
        return _slot(
            context,
            statusAlerts(
                faults: n,
                alarms: alarms,
                weather: weather ? w.level : AlertLevel.none),
            n,
            alarms);
      },
    );
  }

  Widget _slot(BuildContext context, StatusAlerts s, int faults, int alarms) {
    final p = context.palette;
    if (s.isEmpty) return const SizedBox.shrink();
    final label = [
      if (faults > 0) '$faults fault${faults == 1 ? '' : 's'}',
      if (alarms > 0) '$alarms alarm${alarms == 1 ? '' : 's'}',
    ].join(', ');
    final w = s.weather;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      if (s.fault != null)
        Semantics(
          button: true,
          label: label,
          child: GestureDetector(
            key: const Key('status.alert'),
            behavior: HitTestBehavior.opaque,
            onTap: () => context.dashRead.openSettings('faults'),
            child: SizedBox(
              width: 64,
              height: StatusBar.height,
              child: Icon(
                  s.fault == FaultTone.fault
                      ? Icons.error_rounded
                      : Icons.warning_rounded,
                  size: 30,
                  color: s.fault == FaultTone.fault ? p.fault : p.warn),
            ),
          ),
        ),
      if (w != null)
        Semantics(
          button: true,
          label: 'Weather alert',
          child: GestureDetector(
            key: const Key('status.weather'),
            behavior: HitTestBehavior.opaque,
            onTap: () => context.dashRead.open(kWeatherAppId),
            child: SizedBox(
              width: 56,
              height: StatusBar.height,
              child: Icon(Icons.thunderstorm_rounded,
                  key: Key('status.weather.${w.name}'),
                  size: 30,
                  color: switch (w) {
                    WeatherTone.warning => p.fault,
                    WeatherTone.advisory => p.warn,
                    WeatherTone.muted => p.textDim,
                  }),
            ),
          ),
        ),
    ]);
  }
}

/// SIM / REPLAY / LIVE (bridge counts as live); mixed sources show both,
/// controller first. Live-live shows nothing.
String? sourceMarker(SourceConfig c) {
  String word(SourceMode m) => switch (m) {
        SourceMode.sim => 'SIM',
        SourceMode.replay => 'REPLAY',
        SourceMode.bridge || SourceMode.live => 'LIVE',
      };
  final a = word(c.excar), b = word(c.charger);
  if (a == 'LIVE' && b == 'LIVE') return null;
  return a == b ? a : '$a · $b';
}

class _DevMarker extends StatelessWidget {
  const _DevMarker(this.config);
  final SourceConfig config;

  @override
  Widget build(BuildContext context) {
    final m = sourceMarker(config);
    if (m == null) return const SizedBox.shrink();
    return Text(m,
        key: const Key('status.source'),
        style: context.type.caption.copyWith(
            color: context.palette.textFaint,
            fontSize: 13,
            fontWeight: FontWeight.w700,
            letterSpacing: 2));
  }
}

class _Bluetooth extends StatelessWidget {
  const _Bluetooth({required this.media});
  final MediaSource media;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ValueListenableBuilder<MediaState>(
      valueListenable: media.state,
      builder: (context, s, _) {
        final phone = s.source;
        return Semantics(
          button: true,
          label: phone == null
              ? 'Bluetooth: no phone'
              : 'Bluetooth: ${phone.name}',
          // Cart Dash's own Settings › Bluetooth, never Android's.
          child: GestureDetector(
            key: const Key('status.bluetooth.tap'),
            behavior: HitTestBehavior.opaque,
            onTap: () => context.dashRead.openSettings('bluetooth'),
            child: Icon(Icons.bluetooth_rounded,
                key: const Key('status.bluetooth'),
                size: 26,
                color: phone == null ? p.textFaint : p.text),
          ),
        );
      },
    );
  }
}

class _Clock extends StatefulWidget {
  const _Clock({required this.now});
  final DateTime Function() now;

  @override
  State<_Clock> createState() => _ClockState();
}

class _ClockState extends State<_Clock> {
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 5), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The owner's zone (Settings › Time & date), not the system zone.
    return Text(displayClock.time(widget.now()),
        key: const Key('status.clock'),
        style: context.type.numberM.copyWith(fontWeight: FontWeight.w600));
  }
}
