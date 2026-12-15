import 'dart:async';

import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:media_source/media_source.dart';

import '../apps/weather_app.dart' show kWeatherAppId;
import '../backend.dart';
import '../bus_model.dart';
import '../control/notice_dot.dart';
import '../dash_controller.dart';
import '../faults/expected_alarms.dart';
import '../format.dart';
import '../info_side.dart';
import '../relay/relay_ui.dart';
import '../time/wall_clock.dart';
import '../weather/weather_alerts.dart';
import 'car_stage.dart';
import 'rail.dart';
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
/// down, apps' status widgets, Bluetooth, the battery glyph (beside the
/// clock, to leave the figures their room; the SOC number is on the arch,
/// and here beside the glyph while an app has focus and the stage is away)
/// and the clock. The SIM/REPLAY
/// marker is a faint dev note. Figures that do not fit beside the
/// wordmark (a long cart name) drop whole, from the end.
///
/// With the driver info on the right ([InfoSide.right]) the bar mirrors
/// around the stage: the clock, battery, Bluetooth, app glyphs, link icons
/// and the alert slot lead at the left, then the figures; the wordmark is
/// centred over the stage side (owner: "the cart and logo all on the
/// right"), and the gear and telltales close the bar at the right, on the
/// info side, above the rail.
///
/// Every item goes somewhere on a tap ([StatusTap], at least 48 px wide
/// and the bar's full height): the gear and brakes to Controller, the
/// headlights to Lighting, a figure to its app, the battery to Charging
/// (plugged in) or Battery, a link icon to that link's page, an app's
/// glyph to the app, Bluetooth to Settings › Bluetooth, the clock to Time
/// & date, the wordmark to Display and the dev marker to Data sources.
///
/// On screen while driving: every text is 24 px; the wordmark and the dev
/// marker are not glance content and fade out while moving.
class StatusBar extends StatelessWidget {
  const StatusBar({super.key});

  static const double height = 56;

  /// The bar's side padding.
  static const double inset = 28;

  /// With the info on the right: the slot over the stage and the rail
  /// (from the stage's inner edge to the bar's inset) that holds the
  /// wordmark and the telltales.
  static const double stageSlot = CarStage.width + Rail.width - inset;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final bus = context.bus;
    final dash = context.dash;
    final moving = bus.moving;
    final soc = bus.displaySoc;
    final charging = dash.backend.hasChargerLink
        ? bus.flag(Keys.chargerCharging) ?? false
        : !bus.stale(Keys.batteryState) &&
            bus.text(Keys.batteryState) == 'charging';
    final side = dash.settings.infoSide;
    // The owner's pinned figures from the apps that offer them, minus any
    // shown elsewhere right now or with nothing to show (no tide data, not
    // plugged in).
    final stats = [
      for (final id in dash.settings.topBar)
        if (dash.registry.topBarStat(id) case final o?
            when !o.stat.shownElsewhere(dash) &&
                (o.app.id != 'builtin.controller' ||
                    dash.backend.deviceFor(DashDeviceRole.controller)?.state !=
                        DashDeviceState.absent) &&
                (o.stat.id != 'charger.status' || dash.backend.hasChargerLink))
          if (o.stat.figure(context) != null) o
    ];
    final socPinned = stats.any((o) => o.stat.id == 'pack.soc');
    // One run, StatusBar.height tall: what wraps is clipped away, and
    // nothing runs into the wordmark.
    final figures = Wrap(
      spacing: 6,
      runSpacing: height,
      clipBehavior: Clip.hardEdge,
      children: [
        for (final (:app, :stat) in stats)
          StatusTap(
              key: Key('status.stat.${stat.id}.tap'),
              label: stat.label,
              onTap: () => context.dashRead
                  .open(stat.opens ?? app.id, section: stat.section),
              child: TopBarFigure(stat)),
        _Fade(
          visible: !moving,
          child: _DevMarker(dash.backend.config),
        ),
      ],
    );
    final wordmark = _Fade(
      visible: !moving,
      child: StatusTap(
        key: const Key('status.wordmark.tap'),
        label: 'Display settings',
        onTap: () => context.dashRead.openSettings('display'),
        child: Text(
            (dash.settings.cartName ?? dash.profile.wordmark).toUpperCase(),
            key: const Key('status.wordmark'),
            style: context.type.caption.copyWith(
                color: p.text,
                fontSize: 15,
                fontWeight: FontWeight.w800,
                letterSpacing: 6)),
      ),
    );
    // The phone-like end, from the alert slot out to the clock.
    final system = <Widget>[
      // Settings shows the faults itself, Weather its alerts.
      _Alert(
          faults: dash.currentApp != kSettingsAppId,
          weather: dash.currentApp != kWeatherAppId),
      ..._linkIcons(context, bus),
      for (final a in dash.registry.enabled)
        if (a.status != null && !_onScreen(dash, a.id))
          if (a.status!(context) case final w?)
            StatusTap(
                key: Key('status.app.${a.id}'),
                label: a.label,
                onTap: () => context.dashRead.open(a.id),
                child: w),
      // Taps to Settings › Bluetooth itself (a 48 px target as well).
      _Bluetooth(media: dash.media),
      // The battery opens Charging (owner: "battery would go to charger").
      StatusTap(
        key: const Key('status.battery.tap'),
        label: 'Charging',
        onTap: () => context.dashRead.open('builtin.charging'),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          BatteryGlyph(
              key: const Key('status.battery'),
              level: soc.value,
              charging: charging,
              color: soc.stale ? p.textFaint : null),
          // The number too while the stage (which carries it on the arch)
          // is away: the HUD has none (unless the owner pinned it).
          if (dash.focusLayout && !socPinned) ...[
            const SizedBox(width: 8),
            ValueText(fixed(soc.value),
                key: const Key('status.soc'),
                unit: '%',
                gap: '',
                stale: soc.stale,
                style: context.type.numberM,
                unitStyle:
                    context.type.numberM.copyWith(fontWeight: FontWeight.w500)),
          ],
        ]),
      ),
      // Control Center: the unseen-notices badge (zero width, centred in
      // the gap; not a tap target by design: pulling the bar down opens
      // the panel).
      const SizedBox(width: 10),
      const NoticeDot(),
      const SizedBox(width: 10),
      StatusTap(
          key: const Key('status.clock.tap'),
          label: 'Time and date',
          onTap: () => context.dashRead.openSettings('time'),
          child: _Clock(now: dash.now)),
    ];
    return SizedBox(
      height: height,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: inset),
        child: Row(
            children: switch (side) {
          InfoSide.left => [
              Expanded(
                child: Row(children: [
                  const DriveTelltales(),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Padding(
                        padding: const EdgeInsets.only(right: 16),
                        child: figures),
                  ),
                ]),
              ),
              wordmark,
              Expanded(
                child: Row(
                    mainAxisAlignment: MainAxisAlignment.end, children: system),
              ),
            ],
          InfoSide.right => [
              ...system.reversed,
              const SizedBox(width: 14),
              Expanded(child: figures),
              SizedBox(
                width: stageSlot,
                child: Row(children: [
                  Expanded(child: Center(child: wordmark)),
                  const DriveTelltales(side: InfoSide.right),
                ]),
              ),
            ],
        }),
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
    final dash = context.dashRead;
    // Each link is drawn as its app's own icon (the charger's pump, the
    // controller's board) with a small badge for the state, so it reads as
    // "charger" or "controller" at a glance; no visible label (the state
    // is the semantics label). The charger opens Charging › Connection,
    // the controller Controller › Info (identity and link).
    void add(
        String key, IconData app, IconData badge, String label, Color color) {
      final charger = key == 'status.charger';
      out.add(StatusTap(
        key: Key('$key.tap'),
        label: charger ? 'Charging connection' : 'Controller',
        onTap: () => charger
            ? dash.open('builtin.charging', section: 'connection')
            : dash.open('builtin.controller', section: 'info'),
        child: Semantics(
          label: label,
          child: LinkIcon(key: Key(key), app: app, badge: badge, color: color),
        ),
      ));
    }

    const pump = Icons.ev_station_rounded,
        board = Icons.developer_board_rounded;
    // Charger link: nothing while it is ready.
    if (dash.backend.hasChargerLink) {
      if (bus.flag(Keys.chargerOtherClient) ?? false) {
        add('status.charger', pump, Icons.smartphone_rounded, 'Charger: phone',
            p.warn);
      } else {
        switch (bus.text(Keys.chargerLink)) {
          case 'ready':
            break;
          case 'connecting' || 'reconnecting':
            add('status.charger', pump, Icons.sync_rounded,
                'Charger connecting', p.textFaint);
          case 'released':
            add('status.charger', pump, Icons.pause_rounded, 'Charger released',
                p.textDim);
          default:
            add('status.charger', pump, Icons.close_rounded, 'No charger',
                p.textFaint);
        }
      }
    }
    // Controller link: nothing while connected.
    if (dash.backend.deviceFor(DashDeviceRole.controller)?.state !=
        DashDeviceState.absent) {
      switch (bus.text(Keys.ctrlLink)) {
        case 'connected':
          break;
        case 'connecting':
          add('status.controller', board, Icons.sync_rounded,
              'Controller connecting', p.textFaint);
        case 'lost':
          add('status.controller', board, Icons.close_rounded,
              'Controller lost', p.warn);
        // Cable there, controller silent: the key is off (ACC). Calm, not
        // an alarm.
        case 'off':
          add('status.controller', board, Icons.key_off_rounded, 'Cart off',
              p.textDim);
        default:
          add('status.controller', board, Icons.close_rounded, 'No controller',
              p.textFaint);
      }
    }
    // The relay box, only once one is bound (spec §8): green when ready
    // (with its USB mark), amber while reconnecting or yielded, red
    // after 10 s away, on a wrong or misconfigured box, or an open console.
    final relay = dash.relayStatus;
    final tone = relayGlyphTone(relay, bus[Keys.relayLink], dash.now());
    if (tone != null) {
      final (badge, label) = switch (tone) {
        RelayGlyphTone.ok => (Icons.usb_rounded, 'Relay box ready'),
        RelayGlyphTone.wait => (Icons.sync_rounded, 'Relay box reconnecting'),
        RelayGlyphTone.alarm => (
            Icons.priority_high_rounded,
            'Relay box needs attention'
          ),
      };
      out.add(StatusTap(
        key: const Key('status.relay.tap'),
        label: 'Relay box',
        onTap: () => dash.openSettings(kRelayBoxPage),
        child: Semantics(
          label: label,
          child: LinkIcon(
              key: Key('status.relay.${tone.name}'),
              app: kRelayBoxIcon,
              badge: badge,
              color: switch (tone) {
                RelayGlyphTone.ok => p.charge,
                RelayGlyphTone.wait => p.warn,
                RelayGlyphTone.alarm => p.fault,
              }),
        ),
      ));
    }
    return out;
  }
}

/// The gear letter in its circle, then only while on: the parking brake
/// (red), the brake pedal and the lights. The brakes show only while
/// fresh and only when the active input map has checked that input on a
/// real cart (`ctrl.inputs_verified`): unknown, stale, unverified or not
/// sensed shows nothing. The lights come from the relay box's readback of
/// each light function (running lights and low beams green, high beams
/// blue, as on a car cluster), shown only when the function is bound and
/// on; without a low-beam relay, the headlight icon follows `body.lights`
/// (the headlight input Lighting settings chose; unknown, so hidden, while
/// that is Not sensed). Like the parking brake, they show on every screen.
///
/// The gear sits at the bar's outer edge on the info [side], the
/// telltales running inwards from it. A tap on the gear or a brake opens
/// Controller (Live), on a light Lighting.
class DriveTelltales extends StatelessWidget {
  const DriveTelltales({super.key, this.side = InfoSide.left});
  final InfoSide side;

  /// The gear circle: as large as the bar allows.
  static const double gearSize = 46;
  static const double iconSize = 34;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final bus = context.bus;
    final verified = bus.list(Keys.ctrlInputsVerified);
    bool telltale(String key, String input) =>
        verified.contains(input) && (bus.flag(key) ?? false) && !bus.stale(key);
    final park = telltale(Keys.parkBrake, 'park_brake');
    final pedal = telltale(Keys.brakePedal, 'brake_pedal');
    // The relay box's light functions, from its readback: shown only when
    // the function is bound (its key exists), fresh and on. Top-level like
    // the parking brake: shown on every screen, Lighting included.
    bool relay(String id) {
      final s = bus[Keys.accessory(id)];
      return s != null && s.isFresh && (s.asBool ?? false);
    }

    final low = relay('light.low_beam');
    final high = relay('light.high_beam');
    final running = relay('light.running');
    // The sensed headlights (Lighting settings › Sensing), unless the
    // low-beam relay already says.
    final lamp = !low && (bus.flag(Keys.bodyLights) ?? false);
    void lights() => context.dashRead.open('builtin.lighting');
    void controller() => context.dashRead.open('builtin.controller');
    final controllerPresent =
        context.dash.backend.deviceFor(DashDeviceRole.controller)?.state !=
            DashDeviceState.absent;
    final items = [
      if (controllerPresent)
        StatusTap(
            key: const Key('status.gear.tap'),
            label: 'Controller',
            onTap: controller,
            child: GearCircle(
                key: const Key('status.gear'),
                size: gearSize,
                gear: bus.text(Keys.gear),
                stale: bus.stale(Keys.gear))),
      if (park && controllerPresent)
        StatusTap(
            key: const Key('status.park_brake.tap'),
            label: 'Controller',
            onTap: controller,
            child: ParkingBrakeIcon(
                key: const Key('status.park_brake'),
                size: iconSize,
                color: p.fault,
                label: 'Parking brake')),
      if (pedal && controllerPresent)
        StatusTap(
            key: const Key('status.brake.tap'),
            label: 'Controller',
            onTap: controller,
            child: const BrakeIcon(
                key: Key('status.brake'), size: iconSize, label: 'Brake on')),
      if (lamp)
        StatusTap(
            key: const Key('status.headlights.tap'),
            label: 'Lighting',
            onTap: lights,
            // The low beams, sensed (the ILL wire on this cart): green, as on
            // a car cluster.
            child: const HeadlampIcon(
                key: Key('status.headlights'),
                size: iconSize,
                color: kLampGreen,
                label: 'Low beams on')),
      if (running)
        StatusTap(
            key: const Key('status.running.tap'),
            label: 'Lighting',
            onTap: lights,
            child: const RunningLightsIcon(
                key: Key('status.running'),
                size: iconSize * .8,
                color: kLampGreen,
                label: 'Running lights on')),
      if (low)
        StatusTap(
            key: const Key('status.low_beam.tap'),
            label: 'Lighting',
            onTap: lights,
            child: const HeadlampIcon(
                key: Key('status.low_beam'),
                size: iconSize,
                color: kLampGreen,
                label: 'Low beams on')),
      if (high)
        StatusTap(
            key: const Key('status.high_beam.tap'),
            label: 'Lighting',
            onTap: lights,
            child: const HighBeamIcon(
                key: Key('status.high_beam'),
                size: iconSize,
                label: 'High beams on')),
    ];
    return Row(
        mainAxisSize: MainAxisSize.min,
        children: switch (side) {
          InfoSide.left => items,
          InfoSide.right => items.reversed.toList(),
        });
  }
}

/// A link's icon: the app's own icon, and a small state [badge] in a
/// cut-out at its lower right.
class LinkIcon extends StatelessWidget {
  const LinkIcon(
      {super.key, required this.app, required this.badge, required this.color});
  final IconData app;
  final IconData badge;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return SizedBox(
      width: 34,
      height: 34,
      child: Stack(children: [
        Positioned(left: 0, top: 0, child: Icon(app, size: 28, color: color)),
        Positioned(
          right: 0,
          bottom: 0,
          child: Container(
            width: 17,
            height: 17,
            decoration:
                BoxDecoration(color: p.background, shape: BoxShape.circle),
            alignment: Alignment.center,
            child: Icon(badge, size: 14, color: color),
          ),
        ),
      ]),
    );
  }
}

/// A status-bar item that goes somewhere on a tap: at least
/// [minWidth] wide and the bar's full height (a glove-sized target), the
/// item centred in it, announced as a button whose tap hint names the
/// destination (the item keeps its own label: "Parking brake").
class StatusTap extends StatelessWidget {
  const StatusTap({
    super.key,
    required this.label,
    required this.onTap,
    required this.child,
  });

  /// Where the tap goes, the screen reader's hint ("Controller",
  /// "Lighting").
  final String label;
  final VoidCallback onTap;
  final Widget child;

  static const double minWidth = 48;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        onTap: onTap,
        onTapHint: label,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
                minWidth: minWidth,
                minHeight: StatusBar.height,
                maxHeight: StatusBar.height),
            child: Center(widthFactor: 1, child: child),
          ),
        ),
      );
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
String? sourceMarker(SourceConfig c,
    {bool controller = true, bool charger = true}) {
  String word(SourceMode m) => switch (m) {
        SourceMode.sim => 'SIM',
        SourceMode.replay => 'REPLAY',
        SourceMode.bridge || SourceMode.live => 'LIVE',
      };
  final modes = {if (controller) word(c.excar), if (charger) word(c.charger)};
  return modes.any((mode) => mode != 'LIVE') ? modes.join(' · ') : null;
}

/// Tap -> Settings › Data sources.
class _DevMarker extends StatelessWidget {
  const _DevMarker(this.config);
  final SourceConfig config;

  @override
  Widget build(BuildContext context) {
    final backend = context.dash.backend;
    final m = sourceMarker(config,
        controller:
            backend.deviceFor(DashDeviceRole.controller)?.supported ?? true,
        charger: backend.hasChargerLink);
    if (m == null) return const SizedBox.shrink();
    return StatusTap(
      key: const Key('status.source.tap'),
      label: 'Data sources',
      onTap: () => context.dashRead.openSettings('sources'),
      child: Text(m,
          key: const Key('status.source'),
          style: context.type.caption.copyWith(
              color: context.palette.textFaint,
              fontSize: 13,
              fontWeight: FontWeight.w700,
              letterSpacing: 2)),
    );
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
            child: SizedBox(
              width: StatusTap.minWidth,
              height: StatusBar.height,
              child: Icon(Icons.bluetooth_rounded,
                  key: const Key('status.bluetooth'),
                  size: 26,
                  color: phone == null ? p.textFaint : p.text),
            ),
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
