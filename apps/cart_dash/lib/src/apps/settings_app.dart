import 'dart:async';

import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../bluetooth/add_phone_page.dart';
import '../bluetooth/bluetooth_page.dart';
import '../bluetooth/phone_bluetooth.dart';
import '../bus_model.dart';
import '../cart_profile.dart';
import '../control/system_bars.dart';
import '../dash_controller.dart';
import '../faults/expected_alarms.dart';
import '../format.dart';
import '../head_unit/audio/sound_page.dart' show kSoundAppId;
import '../head_unit/head_unit.dart';
import '../info_side.dart';
import '../registry.dart';
import '../settings.dart';
import '../shell/car_stage.dart' show sceneLightFor;
import '../shell/pane.dart';
import '../shell/top_bar_stats.dart';
import '../system/adb_keeper.dart';
import '../time/time_page.dart';
import '../time/wall_clock.dart';
import '../wifi/wifi_page.dart';
import '../wifi/wifi_source.dart';
import 'charger_connection.dart' show ChargerConnectionView;
import 'faults_page.dart';

/// Body colours offered by the picker (white = the render as-is).
const kCartColors = <String, Color>{
  'White': Color(0xFFFFFFFF),
  'Black': Color(0xFF2B2D30),
  'Silver': Color(0xFFB9BEC5),
  'Champagne': Color(0xFFD9C6A3),
  'Red': Color(0xFFC6262E),
  'Blue': Color(0xFF2C5DB8),
  'Green': Color(0xFF2E7D4F),
  'Yellow': Color(0xFFE8C02E),
};

/// Settings (parked only): a list of pages (Faults first, with the active
/// count; Theme & display ("Island · Auto"), with its Top bar page;
/// Time & date; Home; Charger;
/// Trips; Data sources;
/// About). The status-bar fault
/// icon opens Faults directly.
class SettingsPane extends StatelessWidget {
  const SettingsPane({super.key});

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    void back() => dash.openSettings();
    return PaneMaxWidth(
      child: switch (dash.settingsPage) {
        'faults' => FaultsPage(onBack: back),
        'wifi' when dash.wifi != null =>
          WifiPage(wifi: dash.wifi!, onBack: back),
        'bluetooth' => BluetoothPage(
            onBack: back,
            onAddPhone: () => dash.openSettings('addphone'),
            onCharger: () => dash.openSettings('chargerlink')),
        // From Media's Phones too; Back returns where it came from.
        'addphone' => AddPhonePage(
            phone: dash.phoneBluetooth,
            onBack: switch (dash.settingsBackApp) {
              final app? => () => dash.open(app),
              null => () => dash.openSettings('bluetooth'),
            }),
        'chargerlink' =>
          ChargerConnectionView(onBack: () => dash.openSettings('bluetooth')),
        'display' => _Page(
            title: kDisplayTitle, onBack: back, child: const _DisplaySection()),
        'topbar' => _Page(
            title: 'Top bar',
            onBack: () => dash.openSettings('display'),
            child: const _TopBarSection()),
        'time' => TimePage(onBack: back, system: dash.headUnit?.systemTime()),
        'home' =>
          _Page(title: 'Home', onBack: back, child: const _HomeSection()),
        'media' =>
          _Page(title: 'Media', onBack: back, child: const _MediaSection()),
        'charger' =>
          _Page(title: 'Charger', onBack: back, child: const _ChargerSection()),
        'trips' =>
          _Page(title: 'Trips', onBack: back, child: const _TripsSection()),
        'sources' => _Page(
            title: 'Data sources',
            onBack: back,
            child: const Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _SourcesSection(),
                  SizedBox(height: 24),
                  _AdbSection()
                ])),
        'about' =>
          _Page(title: 'About', onBack: back, child: const _AboutSection()),
        _ => const _Root(),
      },
    );
  }
}

class _Root extends StatelessWidget {
  const _Root();

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final dash = context.dash;
    final bus = context.bus;
    final faults = bus.list(Keys.faultCodes).length;
    final alarms = unexpectedAlarms(bus, dash.faultLog.catalog).length;
    final active = [
      if (faults > 0) '$faults fault${faults == 1 ? '' : 's'}',
      if (alarms > 0) '$alarms alarm${alarms == 1 ? '' : 's'}',
    ].join(' · ');
    final released =
        bus.flag(Keys.chargerReleased) ?? dash.backend.chargerReleased;
    final c = dash.backend.config;
    // Scrolls: with Wi-Fi (Android) the pages outgrow the pane.
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const PaneHeader(title: 'Settings'),
      const SizedBox(height: 8),
      Expanded(
          child: ListView(children: [
        _Entry('faults', Icons.report_gmailerrorred_rounded, 'Faults',
            value: active.isEmpty ? 'None active' : active,
            valueColor: faults > 0 ? p.fault : (alarms > 0 ? p.warn : null)),
        if (dash.wifi != null)
          ValueListenableBuilder<WifiState>(
            valueListenable: dash.wifi!.state,
            builder: (context, w, _) => _Entry(
                'wifi', Icons.wifi_rounded, 'Wi-Fi',
                value: !w.enabled ? 'Off' : (w.ssid ?? 'Not connected')),
          ),
        if (dash.phoneBluetooth case final bt?)
          ValueListenableBuilder<PhoneBtState>(
            valueListenable: bt.state,
            builder: (context, s, _) => _Entry(
                'bluetooth', Icons.bluetooth_rounded, 'Bluetooth',
                value: s.connected
                    ? s.phoneLabel
                    : (s.enabled == false ? 'Off' : 'No phone')),
          )
        else
          const _Entry('bluetooth', Icons.bluetooth_rounded, 'Bluetooth'),
        // The theme leads: owners looked for it under "Display".
        _Entry('display', Icons.palette_outlined, kDisplayTitle,
            value: displayEntryValue(dash.settings)),
        _Entry('time', Icons.schedule_rounded, 'Time & date',
            value: '${displayClock.time(dash.now())} · '
                '${dash.settings.timeZone == null ? 'System zone' : zoneLabel(dash.settings.timeZone!)}'),
        _Entry('home', Icons.dashboard_customize_outlined, 'Home',
            value: switch (dash.homeLayout.visible.length) {
              1 => '1 widget',
              final n => '$n widgets',
            }),
        _Entry('media', Icons.music_note_rounded, 'Media',
            value: dash.settings.albumArtOnline
                ? 'Album art online'
                : 'Album art off'),
        if (dash.sound != null)
          // Sound is its own app; this entry opens it.
          _Entry('sound', Icons.graphic_eq_rounded, 'Sound',
              value: dash.settings.soundProfile.preset,
              onOpen: () => context.dashRead.open(kSoundAppId)),
        _Entry('charger', Icons.ev_station_rounded, 'Charger',
            value: released ? 'Released' : null),
        _Entry('trips', Icons.route_rounded, 'Trips',
            value: 'Kept past ${tripKeepLabel(dash.settings.tripKeepMeters)}'),
        _Entry('sources', Icons.sensors_rounded, 'Data sources',
            value: c.excar == c.charger
                ? _mode(c.excar)
                : '${_mode(c.excar)} · ${_mode(c.charger)}'),
        const _Entry('about', Icons.info_outline_rounded, 'About'),
      ])),
    ]);
  }

  static String _mode(SourceMode m) => switch (m) {
        SourceMode.sim => 'Simulated',
        SourceMode.replay => 'Replay',
        SourceMode.bridge => 'Bridge',
        SourceMode.live => 'Live',
      };
}

/// The Display page's title and Settings row: the theme is what owners
/// come for, so it is named first.
const kDisplayTitle = 'Theme & display';

/// The Settings row's value: the theme, then day / night ("Island · Auto").
String displayEntryValue(DashSettings s) =>
    '${s.themePack.name} · ${switch (s.theme) {
      ThemeChoice.auto => 'Auto',
      ThemeChoice.day => 'Day',
      ThemeChoice.night => 'Night',
    }}';

class _Entry extends StatelessWidget {
  const _Entry(this.page, this.icon, this.label,
      {this.value, this.valueColor, this.onOpen});
  final String page;

  /// Instead of opening the Settings page [page] (an app of its own).
  final VoidCallback? onOpen;
  final IconData icon;
  final String label;
  final String? value;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: CartTile(
        key: Key('settings.page.$page'),
        semanticLabel: label,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        onTap: onOpen ?? () => context.dashRead.openSettings(page),
        child: SizedBox(
          height: 68,
          child: Row(children: [
            Icon(icon, size: 28, color: p.text),
            const SizedBox(width: 16),
            Expanded(
              child: Text(label,
                  style: t.body.copyWith(fontWeight: FontWeight.w600)),
            ),
            if (value != null)
              Text(value!,
                  key: Key('settings.page.$page.value'),
                  style: t.small.copyWith(
                      color: valueColor ?? p.textDim,
                      fontWeight: valueColor == null
                          ? FontWeight.w500
                          : FontWeight.w700)),
            const SizedBox(width: 6),
            Icon(Icons.chevron_right_rounded, size: 30, color: p.textFaint),
          ]),
        ),
      ),
    );
  }
}

class _Page extends StatelessWidget {
  const _Page({required this.title, required this.onBack, required this.child});
  final String title;
  final VoidCallback onBack;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        PaneHeader(title: title, back: true, onBack: onBack),
        const SizedBox(height: 8),
        Expanded(child: ListView(children: [child])),
      ]);
}

/// A setting: label (and note) above, its control below, full width.
class _Row extends StatelessWidget {
  const _Row({required this.label, this.sub, required this.child});
  final String label;
  final String? sub;
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 22),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(label,
              style: context.type.body.copyWith(fontWeight: FontWeight.w600)),
          if (sub != null) Text(sub!, style: context.type.caption),
          const SizedBox(height: 10),
          child,
        ]),
      );
}

/// A setting with a switch on the right.
class _SwitchRow extends StatelessWidget {
  const _SwitchRow({required this.label, this.sub, required this.toggle});
  final String label;
  final String? sub;
  final Widget toggle;

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.zero,
        child: Row(children: [
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label,
                  style:
                      context.type.body.copyWith(fontWeight: FontWeight.w600)),
              if (sub != null) Text(sub!, style: context.type.caption),
            ]),
          ),
          const SizedBox(width: 12),
          toggle,
        ]),
      );
}

/// "500 yd", "½ mi", "1 mi" for a trip length in metres.
String tripKeepLabel(double m) {
  final mi = m / 1609.344;
  if ((mi - 1).abs() < 1e-6) return '1 mi';
  if ((mi - .5).abs() < 1e-6) return '½ mi';
  if (mi >= .5) return '${mi.toStringAsFixed(2)} mi';
  return '${(m / 0.9144).round()} yd';
}

/// Settings › Trips: how far a drive must go to be logged as a trip.
class _TripsSection extends StatelessWidget {
  const _TripsSection();

  @override
  Widget build(BuildContext context) {
    final s = context.dash.settings;
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) => _Row(
        label: 'Keep trips longer than',
        sub: 'A key on that covers less (moving the cart in the garage, '
            'checking the dash) is not logged',
        child: SegmentedButton<double>(
          key: const Key('settings.tripKeep'),
          showSelectedIcon: false,
          segments: [
            for (final m in kTripKeepChoices)
              ButtonSegment(value: m, label: Text(tripKeepLabel(m))),
          ],
          selected: {
            kTripKeepChoices.reduce((a, b) =>
                (a - s.tripKeepMeters).abs() <= (b - s.tripKeepMeters).abs()
                    ? a
                    : b)
          },
          onSelectionChanged: (v) => s.tripKeepMeters = v.single,
        ),
      ),
    );
  }
}

class _DisplaySection extends StatelessWidget {
  const _DisplaySection();

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final s = context.dash.settings;
    bool sel(Color c) => s.cartColor.toARGB32() == c.toARGB32();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      // Theme first, its day / night control right under the cards: each
      // theme has both looks.
      const _Row(
        label: 'Theme',
        sub: 'Each theme has a day and a night look',
        child: _ThemePicker(),
      ),
      _Row(
        label: 'Day and night',
        sub: 'Auto: night with the headlights on, or from dusk to dawn '
            '(7 PM to 7 AM until the dash has a GPS position)',
        child: SegmentedButton<ThemeChoice>(
          key: const Key('settings.theme'),
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: ThemeChoice.auto, label: Text('Auto')),
            ButtonSegment(value: ThemeChoice.day, label: Text('Day')),
            ButtonSegment(value: ThemeChoice.night, label: Text('Night')),
          ],
          selected: {s.theme},
          onSelectionChanged: (v) => s.theme = v.single,
        ),
      ),
      _Row(
        label: 'Driver info side',
        sub: 'The cart, speed and gear on this side of the screen',
        child: Row(children: [
          SegmentedButton<InfoSide>(
            key: const Key('settings.infoSide'),
            showSelectedIcon: false,
            segments: [
              for (final side in InfoSide.values)
                ButtonSegment(value: side, label: Text(side.label)),
            ],
            selected: {s.infoSide},
            onSelectionChanged: (v) => s.infoSide = v.single,
          ),
          const SizedBox(width: 24),
          InfoSidePreview(side: s.infoSide),
        ]),
      ),
      _Row(
        label: 'Cart name',
        sub: 'Shown at the top of the screen',
        child: TextFormField(
          key: const Key('settings.cartName'),
          initialValue: s.cartName ?? context.dash.profile.wordmark,
          textCapitalization: TextCapitalization.words,
          maxLength: 24,
          onFieldSubmitted: (v) => s.cartName = v,
          onChanged: (v) => s.cartName = v,
        ),
      ),
      _Row(
        label: 'Top bar',
        sub: 'Live figures beside the battery, always in view',
        child: Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            key: const Key('settings.topbar.open'),
            style: TextButton.styleFrom(minimumSize: const Size(64, 64)),
            onPressed: () => context.dashRead.openSettings('topbar'),
            child: Text(switch ([
              for (final id in s.topBar)
                if (context.dash.registry.topBarStat(id) case final o?)
                  o.stat.label
            ]) {
              [] => 'Choose figures',
              final l => l.join(' · '),
            }),
          ),
        ),
      ),
      _Row(
        label: 'Cart colour',
        sub: 'Tints the body paint on the stage (never the seats or roof)',
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Wrap(children: [
            for (final e in kCartColors.entries)
              Semantics(
                label: e.key,
                selected: sel(e.value),
                button: true,
                child: GestureDetector(
                  key: Key('settings.color.${e.key}'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => s.cartColor = e.value,
                  child: SizedBox(
                    width: 64,
                    height: 64,
                    child: Center(
                      child: Container(
                        width: 54,
                        height: 54,
                        padding: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                              color:
                                  sel(e.value) ? p.accent : Colors.transparent,
                              width: 3),
                        ),
                        child: Container(
                          decoration: BoxDecoration(
                            color: e.value,
                            shape: BoxShape.circle,
                            border: Border.all(color: p.line, width: 1.5),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ]),
          const SizedBox(height: 10),
          Row(children: [
            Text('Custom', style: context.type.caption),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Slider(
                  key: const Key('settings.hue'),
                  value: HSVColor.fromColor(s.cartColor).hue,
                  max: 359,
                  onChanged: (h) =>
                      s.cartColor = HSVColor.fromAHSV(1, h, .75, .80).toColor(),
                ),
              ),
            ),
            Text(hexColor(s.cartColor), style: context.type.caption),
          ]),
        ]),
      ),
      const _DimSection(),
      const SystemStatusBarSwitch(), // Control Center: hide the system bar.
    ]);
  }
}

/// Display › Theme: one card per [ThemePack] showing both its looks side
/// by side, day | night, each in that palette and scene (the one showing
/// now lit by the sun as it is now, and its label bold). Tap to choose.
class _ThemePicker extends StatelessWidget {
  const _ThemePicker();

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final dash = context.dash;
    final s = dash.settings;
    return ListenableBuilder(
      listenable: dash.sky,
      builder: (context, _) {
        final light = sceneLightFor(dash.sky.sky);
        final night = p.isNight;
        return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final (i, pack) in ThemePack.all.indexed) ...[
            if (i > 0) const SizedBox(width: 16),
            Expanded(
              child: Semantics(
                label: '${pack.name} theme',
                selected: s.themePack == pack,
                button: true,
                child: GestureDetector(
                  key: Key('settings.themePack.${pack.id}'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => s.themePack = pack,
                  child: Container(
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      borderRadius:
                          BorderRadius.circular(CartMetrics.tileRadius),
                      border: Border.all(
                          color: s.themePack == pack
                              ? p.accent
                              : Colors.transparent,
                          width: 3),
                    ),
                    child: ClipRRect(
                      borderRadius:
                          BorderRadius.circular(CartMetrics.tileRadius - 5),
                      child: CartTheme(
                        palette: pack.palette(night: night),
                        pack: pack,
                        child: _Swatch(
                            pack: pack,
                            night: night,
                            light: light,
                            cartColor: s.cartColor),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ]);
      },
    );
  }
}

/// One theme's preview card: its day and night scenes side by side, then
/// its name and colours in the look showing now.
class _Swatch extends StatelessWidget {
  const _Swatch(
      {required this.pack,
      required this.night,
      required this.light,
      required this.cartColor});
  final ThemePack pack;

  /// Which look is showing now.
  final bool night;

  /// The sun as it is now (null without sun data).
  final SceneLight? light;
  final Color cartColor;

  /// The night half's sky when it is not night now: a waxing gibbous moon
  /// over the sea, so the preview shows what night looks like.
  static const _nightLight = SceneLight(
      sunElevationDeg: -24,
      sunAzimuthDeg: 250,
      moonPhase: .38,
      moonIllumination: .85);

  Widget _half(BuildContext context, {required bool dark}) {
    final palette = pack.palette(night: dark);
    final now = dark == night;
    // The real sky only where it matches the half (night with the lights
    // on at noon is still a night palette, but not a night sky).
    final real = light;
    final lit = dark
        ? (real != null && real.sunElevationDeg < -6 ? real : _nightLight)
        : (real != null && real.sunElevationDeg > 0
            ? real
            : SceneLight.fallback(night: false));
    final t = context.type;
    return CartTheme(
      palette: palette,
      pack: pack,
      child: Stack(children: [
        Positioned.fill(child: ThemePreview(light: lit, cartColor: cartColor)),
        Positioned(
          left: 8,
          bottom: 6,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
                color: palette.background.withValues(alpha: .82),
                borderRadius: BorderRadius.circular(8)),
            child: Text(dark ? 'Night' : 'Day',
                key: Key('settings.themePack.${pack.id}.'
                    '${dark ? 'night' : 'day'}'),
                style: t.caption.copyWith(
                    fontSize: 13,
                    color: now ? palette.text : palette.textDim,
                    fontWeight: now ? FontWeight.w800 : FontWeight.w600)),
          ),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    Widget chip(Color c) => Container(
        width: 14,
        height: 14,
        margin: const EdgeInsets.only(left: 6),
        decoration: BoxDecoration(
            color: c,
            shape: BoxShape.circle,
            border: Border.all(color: p.line)));
    return ColoredBox(
      color: p.surface,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SizedBox(
          height: 118,
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Expanded(child: _half(context, dark: false)),
            const SizedBox(width: 2),
            Expanded(child: _half(context, dark: true)),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 12, 12),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                child: Text(pack.name,
                    style: t.body
                        .copyWith(fontWeight: FontWeight.w700, color: p.text)),
              ),
              chip(p.background),
              chip(p.accent),
              chip(p.charge),
            ]),
            Text(pack.blurb,
                maxLines: 2, style: t.caption.copyWith(color: p.textDim)),
          ]),
        ),
      ]),
    );
  }
}

/// Display › Driver info side: the screen in miniature, the info (an arch
/// on the stage) on the chosen side, the pane beside it and the rail at the
/// far right, as the shell lays them out.
class InfoSidePreview extends StatelessWidget {
  const InfoSidePreview({super.key, required this.side});
  final InfoSide side;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    Widget box(Widget? child, {required int flex, Color? color}) => Expanded(
          flex: flex,
          child: Container(
            margin: const EdgeInsets.all(2),
            decoration: BoxDecoration(
                color: color ?? p.surfaceHigh,
                borderRadius: BorderRadius.circular(4)),
            child: child,
          ),
        );
    final info = box(
        flex: 544,
        color: p.surface,
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 6, 14, 4),
          child: StageArch(color: p.accent, radius: 8, stroke: 2),
        ));
    final pane = box(null, flex: 640);
    final rail = box(null, flex: 96, color: p.line);
    return Semantics(
      label: 'Driver info on the ${side.label.toLowerCase()}',
      excludeSemantics: true,
      child: Container(
        key: const Key('settings.infoSide.preview'),
        width: 136,
        height: 56,
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(
            color: p.background,
            border: Border.all(color: p.line, width: 1.5),
            borderRadius: BorderRadius.circular(8)),
        child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: switch (side) {
              InfoSide.left => [info, pane, rail],
              InfoSide.right => [pane, info, rail],
            }),
      ),
    );
  }
}

/// Display › Dim when idle (burn-in protection; see DimLayer).
class _DimSection extends StatelessWidget {
  const _DimSection();

  @override
  Widget build(BuildContext context) {
    final s = context.dash.settings;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.only(bottom: 22),
        child: CartTile(
          padding: const EdgeInsets.fromLTRB(20, 16, 12, 16),
          onTap: () => s.dimWhenIdle = !s.dimWhenIdle,
          child: _SwitchRow(
            label: 'Dim when idle',
            sub: 'Parked and untouched, the screen dims to protect it, and '
                'later shows only the charge and time. Never while driving; '
                'a touch wakes it',
            toggle: Switch(
              key: const Key('settings.dim'),
              value: s.dimWhenIdle,
              onChanged: (v) => s.dimWhenIdle = v,
            ),
          ),
        ),
      ),
      if (s.dimWhenIdle) ...[
        _Row(
          label: 'Dim after',
          child: SegmentedButton<int>(
            key: const Key('settings.dimDelay'),
            showSelectedIcon: false,
            segments: [
              for (final m in kDimDelays)
                ButtonSegment(value: m, label: Text('$m min')),
            ],
            selected: {s.dimDelayMinutes},
            onSelectionChanged: (v) => s.dimDelayMinutes = v.single,
          ),
        ),
        _Row(
          label: 'Dim level',
          sub: 'How much light is left while dimmed',
          child: SegmentedButton<double>(
            key: const Key('settings.dimLevel'),
            showSelectedIcon: false,
            segments: [
              for (final l in kDimLevels)
                ButtonSegment(value: l, label: Text('${(l * 100).round()}%')),
            ],
            selected: {
              kDimLevels.reduce((a, b) =>
                  (a - s.dimLevel).abs() <= (b - s.dimLevel).abs() ? a : b)
            },
            onSelectionChanged: (v) => s.dimLevel = v.single,
          ),
        ),
      ],
    ]);
  }
}

/// Settings › Media: the opt-in album-art lookup.
class _MediaSection extends StatelessWidget {
  const _MediaSection();

  @override
  Widget build(BuildContext context) {
    final settings = context.dash.settings;
    final on = settings.albumArtOnline;
    return CartTile(
      padding: const EdgeInsets.fromLTRB(20, 16, 12, 16),
      onTap: () => settings.albumArtOnline = !on,
      child: _SwitchRow(
        label: 'Look up album art online',
        sub: "Sends the song title and artist to Apple's iTunes search to "
            "find the cover. Only on a network that isn't metered; covers are "
            'saved on the head unit.',
        toggle: Switch(
          key: const Key('settings.albumArtOnline'),
          value: on,
          onChanged: (v) => settings.albumArtOnline = v,
        ),
      ),
    );
  }
}

class _ChargerSection extends StatefulWidget {
  const _ChargerSection();

  @override
  State<_ChargerSection> createState() => _ChargerSectionState();
}

class _ChargerSectionState extends State<_ChargerSection> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final bus = context.bus;
    final b = dash.backend;
    final released = bus.flag(Keys.chargerReleased) ?? b.chargerReleased;
    Future<void> set(bool v) async {
      setState(() => _busy = true);
      try {
        await b.setChargerReleased(v);
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    }

    final settings = dash.settings;
    final acceptedAt = settings.chargerNoticeAcceptedAt;
    final accepted = settings.chargerNoticeAccepted;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      CartTile(
        padding: const EdgeInsets.fromLTRB(20, 16, 12, 16),
        onTap: _busy ? null : () => set(!released),
        child: _SwitchRow(
          label: 'Release charger',
          sub: 'Drops the charger link so the phone app can connect',
          toggle: Switch(
            key: const Key('settings.release'),
            value: released,
            onChanged: _busy ? null : set,
          ),
        ),
      ),
      const SizedBox(height: 12),
      CartTile(
        padding: const EdgeInsets.fromLTRB(20, 16, 12, 16),
        child: Row(children: [
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Charger command notice',
                  style:
                      context.type.body.copyWith(fontWeight: FontWeight.w600)),
              Text(
                  key: const Key('settings.chargerNotice.status'),
                  acceptedAt != null
                      ? 'Accepted ${shortDateText(acceptedAt, dash.now())}'
                          ' · not shown again'
                      : accepted
                          ? 'Accepted until the dash restarts'
                          : 'Shown before the first Start or Stop',
                  style: context.type.caption),
            ]),
          ),
          const SizedBox(width: 12),
          TextButton(
            key: const Key('settings.chargerNotice.reset'),
            onPressed: accepted ? settings.resetChargerNotice : null,
            child: const Text('Show the charger command notice again'),
          ),
        ]),
      ),
    ]);
  }
}

class _SourcesSection extends StatefulWidget {
  const _SourcesSection();

  @override
  State<_SourcesSection> createState() => _SourcesSectionState();
}

class _SourcesSectionState extends State<_SourcesSection> {
  SourceConfig? _draft;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final current = dash.backend.config;
    final d = _draft ?? current;
    final t = context.type;
    Widget seg<T extends Object>(String key, List<(T, String)> opts, T value,
            void Function(T) set) =>
        SegmentedButton<T>(
          key: Key(key),
          showSelectedIcon: false,
          segments: [
            for (final (v, l) in opts) ButtonSegment(value: v, label: Text(l)),
          ],
          selected: {value},
          onSelectionChanged: (v) => setState(() => set(v.single)),
        );
    final changed = d.toString() != current.toString();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _Row(
        label: 'Controller',
        sub: 'Live = the FTDI cable on the head unit; Bridge = '
            'tools/excar_tcp_bridge.py on ${d.bridgeHost}:${d.bridgePort}',
        child: seg<SourceMode>(
            'settings.excar',
            const [
              (SourceMode.sim, 'Sim'),
              (SourceMode.replay, 'Replay'),
              (SourceMode.bridge, 'Bridge'),
              (SourceMode.live, 'Live'),
            ],
            d.excar,
            (v) => _draft = d.copyWith(excar: v)),
      ),
      _Row(
        label: 'Charger',
        sub: 'Live = the Lester charger over Bluetooth',
        child: seg<SourceMode>(
            'settings.charger',
            const [(SourceMode.sim, 'Sim'), (SourceMode.live, 'Live')],
            d.charger,
            (v) => _draft = d.copyWith(charger: v)),
      ),
      _Row(
        label: 'Simulator scenario',
        child: seg<SimScenario>(
            'settings.scenario',
            const [
              (SimScenario.drive, 'Drive'),
              (SimScenario.charging, 'Charging')
            ],
            d.scenario,
            (v) => _draft = d.copyWith(scenario: v)),
      ),
      Row(children: [
        Expanded(
          child: Text(dash.sourceError ?? 'Now: ${_describe(current)}',
              key: const Key('settings.sourceStatus'),
              style: t.caption.copyWith(
                  color:
                      dash.sourceError != null ? context.palette.warn : null)),
        ),
        const SizedBox(width: 12),
        FilledButton(
          key: const Key('settings.applySources'),
          onPressed: changed
              ? () async {
                  await dash.applySources(d);
                  if (mounted) setState(() => _draft = null);
                }
              : null,
          child: const Text('Apply'),
        ),
      ]),
    ]);
  }

  static String _describe(SourceConfig c) =>
      'controller ${c.excar.name}, charger ${c.charger.name}, '
      'scenario ${c.scenario.name}';
}

String _sourceWord(SourceMode m) => switch (m) {
      SourceMode.live => 'live',
      SourceMode.bridge => 'live (bridge)',
      SourceMode.sim => 'simulated',
      SourceMode.replay => 'replay',
    };

class _AboutSection extends StatelessWidget {
  const _AboutSection();

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final dash = context.dash;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Cart Dash 0.1.0',
          style: t.body.copyWith(fontWeight: FontWeight.w600)),
      Text(
          'Data: controller ${_sourceWord(dash.backend.config.excar)}, '
          'charger ${_sourceWord(dash.backend.config.charger)}',
          key: const Key('about.sources'),
          style: t.small),
      Text('Cart: ${dash.profile.name}', style: t.small),
      if (dash.headUnit case final unit?) ...[
        Text('Head unit: ${unit.displayName}', style: t.small),
        if (_identityLine(unit.identity) case final line?)
          Text(line, style: t.small),
      ],
      const SizedBox(height: 14),
      Text(
          'Read-only: the dash never writes to the motor controller. Charger '
          'commands are Start and Stop only, each confirmed by a hold on the '
          'Charging page: with the live charger they are sent and checked, '
          'with the simulator they are only logged.',
          style: t.small),
      const SizedBox(height: 10),
      Text(
          'Art: cart-gfx renders (ComfyUI), stand-ins. Font: Montserrat, SIL '
          'Open Font License 1.1. Icons: Material Symbols.',
          style: t.small),
      const SizedBox(height: 10),
      Text(
          'Not affiliated with or endorsed by the makers of the cart, its '
          'controller or its charger.',
          style: t.small),
    ]);
  }
}

/// The detected unit's own identity, for the reversing notes: model,
/// firmware build and QF platform where the unit reports them.
String? _identityLine(HeadUnitIdentity id) {
  final parts = [
    id.model,
    id.prop('ro.build.display.id'),
    if (id.prop('ro.qf.platform') case final p?) 'QF $p',
    if (id.sdkInt case final sdk?) 'SDK $sdk',
  ].whereType<String>();
  return parts.isEmpty ? null : parts.join(' · ');
}

class _HomeSection extends StatelessWidget {
  const _HomeSection();

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final n = dash.homeLayout.visible.length;
    return _Row(
      label: 'Widgets',
      sub: '$n on Home. You can also long-press Home to edit it.',
      child: TextButton(
        key: const Key('settings.home.edit'),
        style: TextButton.styleFrom(minimumSize: const Size(64, 64)),
        onPressed: dash.editHome,
        child: const Text('Edit widgets'),
      ),
    );
  }
}

/// Settings › Top bar: which live figures sit beside the battery glyph, in
/// order (up to [kTopBarMax]). Pinned ones are listed first, in bar order.
class _TopBarSection extends StatelessWidget {
  const _TopBarSection();

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final dash = context.dash;
    final s = dash.settings;
    final offered = dash.registry.topBarStats;
    final on = [
      for (final id in s.topBar)
        if (dash.registry.topBarStat(id) case final o?) o.stat
    ];
    final full = on.length >= kTopBarMax;
    void set(List<TopBarStat> l) => s.topBar = [
          for (final st in l) st.id,
          // Ids no enabled app offers now (an app switched off, a figure
          // since removed) keep their place at the end.
          for (final id in s.topBar)
            if (dash.registry.topBarStat(id) == null) id
        ];

    Widget row(TopBarStat st, int? i) => Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: CartTile(
            key: Key('settings.topbar.${st.id}'),
            padding: const EdgeInsets.fromLTRB(20, 8, 12, 8),
            onTap: i == null && full
                ? null
                : () => set(i == null ? [...on, st] : ([...on]..remove(st))),
            child: SizedBox(
              height: 64,
              child: Row(children: [
                Icon(st.icon, size: 26, color: p.textDim),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(st.label,
                      maxLines: 2,
                      style: context.type.body
                          .copyWith(fontWeight: FontWeight.w600)),
                ),
                // The live figure as the bar shows it ("—" while there is
                // nothing to show).
                ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 180),
                    child: FittedBox(
                        fit: BoxFit.scaleDown, child: TopBarFigure(st))),
                const SizedBox(width: 8),
                if (i != null && i > 0)
                  IconButton(
                    key: Key('settings.topbar.${st.id}.up'),
                    tooltip: 'Move left',
                    constraints:
                        const BoxConstraints(minWidth: 64, minHeight: 64),
                    icon: Icon(Icons.arrow_upward_rounded, color: p.text),
                    onPressed: () => set([...on]
                      ..removeAt(i)
                      ..insert(i - 1, st)),
                  )
                else
                  const SizedBox(width: 64),
                Switch(
                  key: Key('settings.topbar.${st.id}.switch'),
                  value: i != null,
                  onChanged: i == null && full
                      ? null
                      : (v) => set(v ? [...on, st] : ([...on]..remove(st))),
                ),
              ]),
            ),
          ),
        );

    Widget heading(String text, {IconData? icon, Key? key}) => Padding(
          key: key,
          padding: const EdgeInsets.fromLTRB(4, 8, 4, 10),
          child: Row(children: [
            if (icon != null) ...[
              Icon(icon, size: 22, color: p.textDim),
              const SizedBox(width: 10),
            ],
            Text(text,
                style: context.type.small
                    .copyWith(color: p.textDim, fontWeight: FontWeight.w700)),
          ]),
        );

    // The rest, grouped by the app that offers them, in app order.
    final groups = <AppEntry, List<TopBarStat>>{};
    for (final (:app, :stat) in offered) {
      if (!on.contains(stat)) (groups[app] ??= []).add(stat);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Text(
            'Up to $kTopBarMax figures beside the battery, left to right in '
            'this order; a tap on one opens its app. A figure steps aside '
            'while its own page, widget or the stage shows it, and while it '
            'has nothing to show.',
            key: const Key('settings.topbar.note'),
            style: context.type.caption),
      ),
      if (on.isNotEmpty) heading('In the top bar'),
      for (final (i, st) in on.indexed) row(st, i),
      for (final MapEntry(key: app, value: stats) in groups.entries) ...[
        heading(app.label,
            icon: app.icon, key: Key('settings.topbar.app.${app.id}')),
        for (final st in stats) row(st, null),
      ],
    ]);
  }
}

/// Developer: keep adb on (AdbKeeper.kt). The K706 firmware turns adb off at
/// every key-on; with WRITE_SECURE_SETTINGS granted over adb, Cart Dash puts
/// it back. Hidden where the head unit has no [AdbKeeper] (off Android).
class _AdbSection extends StatefulWidget {
  const _AdbSection();

  @override
  State<_AdbSection> createState() => _AdbSectionState();
}

class _AdbSectionState extends State<_AdbSection> {
  late final AdbKeeper? _keeper = DashScope.read(context).headUnit?.adbKeeper();
  AdbStatus? _status;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final keeper = _keeper;
    if (keeper == null) return;
    final s = await keeper.status();
    if (mounted) setState(() => _status = s);
  }

  Future<void> _set(bool on) async {
    setState(() => _busy = true);
    try {
      final s = await _keeper?.setKeepOn(on);
      if (mounted) setState(() => _status = s);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_keeper == null) return const SizedBox.shrink();
    final s = _status;
    final String sub;
    if (s == null) {
      sub = 'Checking…';
    } else if (!s.granted) {
      sub = 'Needs a one-time grant over adb: pm grant '
          'com.ril3y.cartdash.cart_dash '
          'android.permission.WRITE_SECURE_SETTINGS';
    } else {
      final port = s.tcpPort == null ? '' : ' · wireless port ${s.tcpPort}';
      sub = 'adb is ${s.adbOn ? 'on' : 'off'}$port. Puts adb back on when '
          'the head unit turns it off at key-on.';
    }
    return CartTile(
      padding: const EdgeInsets.fromLTRB(20, 16, 12, 16),
      onTap: (s?.granted ?? false) && !_busy ? () => _set(!s!.keepOn) : null,
      child: _SwitchRow(
        label: 'Keep adb on',
        sub: sub,
        toggle: Switch(
          key: const Key('settings.keepAdb'),
          value: s?.keepOn ?? false,
          onChanged: (s?.granted ?? false) && !_busy ? _set : null,
        ),
      ),
    );
  }
}
