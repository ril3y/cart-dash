import 'dart:async';

import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../backend.dart';
import '../bluetooth/add_phone_page.dart';
import '../bluetooth/bluetooth_page.dart';
import '../bluetooth/phone_bluetooth.dart';
import '../bus_model.dart';
import '../cart_profile.dart';
import '../control/control_center.dart' show ControlCenterScope;
import '../control/system_bars.dart';
import '../dash_controller.dart';
import '../faults/expected_alarms.dart';
import '../format.dart';
import '../head_unit/audio/sound_page.dart' show kSoundAppId;
import '../info_side.dart';
import '../registry.dart';
import '../relay/relay_box_page.dart';
import '../settings.dart';
import '../setup/cart_setup_page.dart';
import '../shell/car_stage.dart' show sceneLightFor;
import '../shell/pane.dart';
import '../shell/top_bar_stats.dart';
import '../system/adb_keeper.dart';
import '../system/launcher_setup.dart';
import '../time/time_page.dart';
import '../time/wall_clock.dart';
import '../wifi/wifi_page.dart';
import '../wifi/wifi_source.dart';
import 'charger_connection.dart' show ChargerConnectionView;
import 'faults_page.dart';

part 'settings/settings_rows.dart';
part 'settings/display_page.dart';
part 'settings/top_bar_page.dart';
part 'settings/sources_page.dart';
part 'settings/about_page.dart';
part 'settings/small_pages.dart';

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
        'chargerlink' when dash.backend.hasChargerLink =>
          ChargerConnectionView(onBack: () => dash.openSettings('bluetooth')),
        kRelayBoxPage => RelayBoxPage(onBack: back),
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
        'charger' when dash.backend.hasChargerLink =>
          _Page(title: 'Charger', onBack: back, child: const _ChargerSection()),
        'trips' =>
          _Page(title: 'Trips', onBack: back, child: const _TripsSection()),
        'cartsetup' => CartSetupPage(onBack: back),
        'sources' => _Page(
            title: 'Data sources',
            onBack: back,
            child: const Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _LauncherSection(),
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
                '${switch (dash.settings.effectiveTimeZone) {
              null => 'System zone',
              final z => zoneLabel(z),
            }}'),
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
        if (dash.backend.hasChargerLink)
          _Entry('charger', Icons.ev_station_rounded, 'Charger',
              value: released ? 'Released' : null),
        if (c.relay != RelayMode.off || dash.relayStore.binding != null)
          _Entry(kRelayBoxPage, Icons.settings_input_component_rounded,
              'Relay box',
              value: _relayValue(bus.text(Keys.relayLink), dash.relayStatus),
              valueColor: dash.relayStatus.bleOpen ||
                      dash.relayStatus.unknownControllers.isNotEmpty
                  ? p.fault
                  : null),
        _Entry('trips', Icons.route_rounded, 'Trips',
            value: 'Kept past ${tripKeepLabel(dash.settings.tripKeepMeters)}'),
        _Entry('cartsetup', Icons.build_outlined, 'Cart setup',
            value: dash.activeSetup == null
                ? 'Unavailable'
                : cartSetupSummary(dash.activeSetup!)),
        _Entry('sources', Icons.sensors_rounded, 'Data sources',
            value: c.excar == c.charger
                ? _mode(c.excar)
                : '${_mode(c.excar)} · ${_mode(c.charger)}'),
        const _Entry('about', Icons.info_outline_rounded, 'About'),
      ])),
    ]);
  }

  static String _relayValue(String? link, RelayStatus s) {
    if (s.bleOpen) return 'BLE open';
    if (s.unknownControllers.isNotEmpty) return 'Unknown controller';
    return switch (link) {
      'ready' => 'Ready · ${s.transport.toUpperCase()}',
      'yielded' => 'Another device has it',
      'unbound' => 'New box found',
      'wrong_box' => 'Wrong box',
      'misconfigured' => 'Channels missing',
      'offline' => 'Offline',
      _ => 'Off',
    };
  }

  static String _mode(SourceMode m) => switch (m) {
        SourceMode.sim => 'Simulated',
        SourceMode.replay => 'Replay',
        SourceMode.bridge => 'Bridge',
        SourceMode.live => 'Live',
      };
}
