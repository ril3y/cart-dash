import 'dart:async';

import 'package:cart_ble/cart_ble.dart' show ChargerBle;
import 'package:cart_core/cart_core.dart';
import 'package:flutter/widgets.dart';
import 'package:media_source/media_source.dart';

import 'backend.dart';
import 'bluetooth/phone_bluetooth.dart';
import 'builtins.dart';
import 'bus_model.dart';
import 'cart_profile.dart';
import 'control/notice_center.dart';
import 'control/notice_producers.dart';
import 'controller/controller_store.dart';
import 'controller/power_monitor.dart';
import 'faults/fault_log.dart';
import 'head_unit/audio/sound_sync.dart';
import 'head_unit/head_unit.dart';
import 'log/session_log.dart';
import 'map/location_trail.dart';
import 'map/map_tiles.dart';
import 'map/offline/offline_maps.dart';
import 'media/album_art.dart';
import 'registry.dart';
import 'settings.dart';
import 'sky/sky_context.dart';
import 'time/wall_clock.dart';
import 'trip/trip_tracker.dart';
import 'weather/weather_service.dart';
import 'widgets/home_layout.dart';
import 'wifi/wifi_source.dart';

/// Builds an UNSTARTED backend; the controller starts it once the previous
/// one has stopped.
typedef BackendFactory = DashBackend Function(SourceConfig config);

/// The one built-in app that receives the charger command port.
const String kChargingAppId = 'builtin.charging';

/// Built-in ids the shell itself navigates to.
const String kHomeAppId = 'builtin.home';
const String kSettingsAppId = 'builtin.settings';
const String kMediaAppId = 'builtin.media';

/// App state: the backend (one CartCore), its bus model, the trip meter,
/// the media source, settings, the app registry, which app is open in the
/// content pane and which Settings page.
class DashController extends ChangeNotifier {
  DashController({
    required DashBackend backend,
    required this.settings,
    required this.registry,
    required this.profile,
    this.headUnit,
    this.sound,
    MediaSource? media,
    MediaSource? simMedia,
    AlbumArtService? albumArt,
    TripTracker? trip,
    TripTracker? simTrip,
    FaultLog? faultLog,
    SessionLog? sessionLog,
    ControllerStore? controllerStore,
    WifiSource? wifi,
    OfflineMaps? offlineMaps,
    WifiSource? simWifi,
    this.chargerBle,
    this.phoneBluetooth,
    MapTiles? mapTiles,
    HomeLayout? homeLayout,
    SkyContext? sky,
    WeatherService? weather,
    NoticeCenter? notices,
    this.homeKey,
    this.backendFactory,
    DateTime Function()? clock,
    String? initialApp,
    String? initialSettingsPage,
  })  : _backend = backend,
        _commands = backend.claimChargerCommands(),
        _bus = BusModel(backend.bus),
        _media = media ?? SimMediaSource(),
        _simMedia = simMedia,
        _albumArt = albumArt,
        _wifi = wifi,
        offlineMaps = offlineMaps ?? OfflineMaps.none(),
        _simWifi = simWifi,
        mapTiles = mapTiles ?? MapTiles.network(profile.map),
        homeLayout =
            homeLayout ?? HomeLayout.memory(registry, defaultHomeLayout()),
        weather = weather ?? WeatherService.none(),
        notices = notices ?? NoticeCenter.memory(clock: clock),
        now = clock ?? DateTime.now,
        sky = sky ?? SkyContext(clock: clock),
        _trip =
            trip ?? TripTracker.memory(tripConfigFor(profile), clock: clock),
        _simTrip = simTrip,
        faultLog = faultLog ?? FaultLog.memory(clock: clock),
        sessionLog = sessionLog ??
            SessionLog.memory(
                clock: clock, invertPackCurrent: profile.invertPackCurrent),
        controllerStore = controllerStore ?? ControllerStore.memory(),
        powerMonitor = PowerMonitor(clock: clock) {
    _attachRecorders(backend);
    _syncTripKeep();
    settings.addListener(_syncTripKeep);
    backend.start();
    _attachViews();
    _current = initialApp ?? kHomeAppId;
    if (!registry.isEnabled(_current)) _current = registry.enabled.first.id;
    _settingsPage = initialSettingsPage;
    registry.addListener(_registryChanged);
    // Before notifyListeners, so listeners see the new zone.
    _syncClock();
    settings.addListener(_syncClock);
    settings.addListener(notifyListeners);
    homeKey?.addListener(goHome);
  }

  /// The head unit's Home key (`HomeKey.instance.presses` on the unit):
  /// each press does what the rail's Home icon does.
  final Listenable? homeKey;

  /// What records from the bus (trip, faults, charge/trip log, controller
  /// store, power): attached to [backend] and [_bus] at start and after
  /// every source switch, so the two lists cannot drift apart.
  void _attachRecorders(DashBackend backend) {
    trip.attach(_bus, profile);
    faultLog.attach(backend, _bus);
    // Charges and trips are recorded whichever screen is open.
    sessionLog.attach(backend.bus);
    controllerStore.attach(backend, _bus);
    powerMonitor.attach(_bus, profile);
  }

  /// What follows the bus for the screens (trail, sky, weather, notices,
  /// the plug watch); attached once the backend has started.
  void _attachViews() {
    trail.attach(_bus);
    sky.attach(_bus);
    weather.attach(_bus);
    _attachNotices(); // Control Center: notice producers.
    _bus.addListener(_watchPlug);
  }

  /// The charger's AC state last seen fresh (stale readings are skipped, so a
  /// link blip during a charge doesn't count as plugging in again).
  bool? _pluggedSeen;

  /// Like a Tesla: plugging the live charger in while the head unit is on
  /// brings up Charging. Only on the change to plugged (and at start-up if
  /// already charging), never again until it is unplugged and replugged.
  void _watchPlug() {
    final b = _bus;
    if (b.stale(Keys.chargerAcPresent)) return;
    final now = b.flag(Keys.chargerAcPresent);
    if (now == null) return;
    final was = _pluggedSeen;
    _pluggedSeen = now;
    if (now &&
        was != true &&
        _backend.config.charger == SourceMode.live &&
        registry.isEnabled(kChargingAppId) &&
        _current != kChargingAppId) {
      open(kChargingAppId);
    }
  }

  /// Settings › Trips: how far a trip must go to be kept.
  void _syncTripKeep() => sessionLog.tripKeepMeters = settings.tripKeepMeters;

  /// Points every wall-clock label at the owner's zone and 12/24 h choice.
  void _syncClock() => displayClock =
      WallClock(zoneId: settings.timeZone, use24h: settings.use24h);

  final DashSettings settings;
  final AppRegistry registry;
  final CartProfile profile;
  final BackendFactory? backendFactory;

  /// The head unit Cart Dash detected at start-up (null in tests that don't
  /// set one). Read-only: shown in Settings › About.
  final HeadUnit? headUnit;

  /// The head unit's sound settings kept in line with the owner's profile
  /// (Settings › Sound); null = the unit has none.
  final SoundSync? sound;
  final DateTime Function() now;

  final MediaSource _media;
  final MediaSource? _simMedia;
  final AlbumArtService? _albumArt;
  final TripTracker _trip;
  final WifiSource? _wifi;
  final WifiSource? _simWifi;

  /// The head unit's Wi-Fi (Android); the simulator only with simulated
  /// cart data on a device without one; null otherwise.
  WifiSource? get wifi => _wifi ?? (simulated ? _simWifi : null);
  final TripTracker? _simTrip;

  /// Cached fault history, odometer log and seen-live fault context.
  final FaultLog faultLog;

  /// Charge and trip sessions and their curves (cart_log): recorded from
  /// the bus for the app's lifetime, shown on Charging and Trips.
  final SessionLog sessionLog;

  /// Map › Offline maps: downloaded areas and their tiles.
  final OfflineMaps offlineMaps;

  /// Controller app: stored settings (cached) and live values.
  final ControllerStore controllerStore;

  /// Controller app › Power: lows, highs, trace, pack resistance.
  final PowerMonitor powerMonitor;

  /// The charger's Bluetooth side (scan, chosen charger); null in tests and
  /// when the charger is simulated from the start.
  final ChargerBle? chargerBle;

  /// The head unit's phone Bluetooth as Settings › Bluetooth reads it
  /// (HeadUnit.phoneBluetooth()); null = the unit does not share it.
  final PhoneBluetooth? phoneBluetooth;

  /// The cart data is simulated (controller source `sim`). Simulated data
  /// never reaches the persisted trip or the real media source.
  bool get simulated => _backend.config.excar == SourceMode.sim;

  /// Now playing, transport, phones and the head-unit volume (not vehicle
  /// data: never on the bus). The simulator only with simulated cart data.
  MediaSource get media => simulated ? (_simMedia ?? _media) : _media;

  /// Covers for the phone's music (opt-in online lookup); null with the
  /// simulator (made-up songs) and where there is none.
  AlbumArtService? get albumArt => simulated ? null : _albumArt;

  /// Trip accounting (This drive / Since charge, range), fed from [bus].
  /// Real data goes to the persisted trip; simulated data to a separate
  /// in-memory one, so simulator miles never show up as real ones.
  TripTracker get trip => simulated ? (_simTrip ?? _trip) : _trip;

  /// Map tiles (network with an on-disk cache; a drawn grid in tests).
  final MapTiles mapTiles;

  /// The owner's widgets on Home (`home.v1`).
  final HomeLayout homeLayout;

  /// This drive's breadcrumb trail (memory only).
  final LocationTrail trail = LocationTrail();

  /// The sun and moon (from `gps.*`, else the saved fix): the sun arc, real
  /// day/night and the Island sky read it.
  final SkyContext sky;

  /// Forecast and official alerts for where the cart is (Weather app, its
  /// widgets, the status-bar alert and the alert banner).
  final WeatherService weather;

  /// Cart Dash's own notifications (the Control Center's list and the
  /// top-bar badge), posted by [NoticeProducers] from the sources above.
  final NoticeCenter notices;
  late final NoticeProducers _noticeProducers = NoticeProducers(notices);

  void _attachNotices() => _noticeProducers.attach(
      bus: _bus,
      weather: weather,
      faultLog: faultLog,
      sessionLog: sessionLog,
      media: media,
      wifi: wifi);

  DashBackend _backend;

  /// Claimed from the backend; only [AppHost] hands it on, and only to the
  /// built-in Charging pane (through [ChargerCommandScope]).
  ChargerCommandPort _commands;
  BusModel _bus;
  bool _switching = false;
  late String _current;
  String? _settingsPage;
  String? _settingsBackApp;
  String? _section;
  int _visit = 0;
  String? _sourceError;
  bool _editingHome = false;

  DashBackend get backend => _backend;
  BusModel get bus => _bus;
  String get currentApp => _current;
  String? get sourceError => _sourceError;

  /// The open Settings page (`faults`, `display`, ...), null = the list.
  String? get settingsPage => _settingsPage;

  /// The app the open Settings page was reached from, when its Back goes
  /// there instead of up (Media's Add phone); null = Back stays in
  /// Settings.
  String? get settingsBackApp => _settingsBackApp;

  /// Where inside the open app a link asked to land ([open]'s `section`:
  /// Charging's `connection`, a Controller tab such as `info`); null = the
  /// app's own start. The pane reads it when it is built; the next [open]
  /// clears it.
  String? get section => _section;

  /// Counts [open]s with a section, so a link into the app already on
  /// screen still lands there (the pane is rebuilt from scratch).
  int get visit => _visit;

  /// The open app takes the full width under the driving HUD (the focus
  /// layout): it wants focus, except Settings › Display, which keeps
  /// the stage (its colour swatches recolour the cart there).
  bool get focusLayout =>
      registry.wantsFocus(_current) &&
      !(_current == kSettingsAppId && _settingsPage == 'display');

  /// The open app asks for the whole screen ([AppEntry.fullScreen]) and the
  /// owner hasn't turned its focus off (then it stays beside the stage);
  /// the shell still falls back to [focusLayout] while the cart moves.
  bool get fullScreenApp => focusLayout && registry.wantsFullScreen(_current);

  /// Home is in edit mode (long-press a widget, or Settings › Home).
  bool get editingHome => _editingHome;

  /// Opens Home in edit mode.
  void editHome() {
    _current = kHomeAppId;
    _editingHome = true;
    notifyListeners();
  }

  void doneEditingHome() {
    if (!_editingHome) return;
    _editingHome = false;
    notifyListeners();
  }

  void open(String id, {String? section}) {
    if (registry[id] == null || !registry.isEnabled(id)) return;
    if (id != kHomeAppId && _editingHome) {
      _editingHome = false;
      notifyListeners();
    }
    // Home on the rail while Home is editing: back to the normal Home.
    if (id == kHomeAppId && _current == kHomeAppId && _editingHome) {
      doneEditingHome();
      return;
    }
    final page = id == kSettingsAppId ? null : _settingsPage;
    if (id == _current && page == _settingsPage && section == null) return;
    _current = id;
    _settingsPage = page;
    _settingsBackApp = null;
    _section = section;
    if (section != null) _visit++;
    notifyListeners();
  }

  void goHome() => open(kHomeAppId);

  /// Opens Settings, on [page] when given (the status-bar fault icon opens
  /// `faults`); [backTo] is the app the page's Back returns to.
  void openSettings([String? page, String? backTo]) {
    _current = kSettingsAppId;
    _settingsPage = page;
    _settingsBackApp = backTo;
    _section = null;
    _editingHome = false;
    notifyListeners();
  }

  void _registryChanged() {
    if (!registry.isEnabled(_current)) _current = kHomeAppId;
    notifyListeners();
  }

  /// Rebuilds the backend for [config] (Settings > Sources). On failure the
  /// running backend stays and [sourceError] says why.
  ///
  /// The old backend is stopped BEFORE the new one starts (the EXCAR bridge
  /// serves one client, and two charger sessions must never overlap), and
  /// "Release charger" carries over: a released charger stays released.
  Future<void> applySources(SourceConfig config) async {
    final make = backendFactory;
    if (make == null) {
      _sourceError = 'Source switching is not available here';
      notifyListeners();
      return;
    }
    if (_switching) return;
    final DashBackend next;
    try {
      next = make(config);
    } on Object catch (e) {
      _sourceError = '$e'.replaceFirst('Unsupported operation: ', '');
      notifyListeners();
      return;
    }
    _switching = true;
    var adopted = false;
    try {
      final old = _backend, oldBus = _bus, oldTrip = trip;
      final released = old.chargerReleased;
      final commands = next.claimChargerCommands();
      await old.dispose();
      if (released) await next.setChargerReleased(true);
      next.start();
      _backend = next;
      adopted = true;
      _commands = commands;
      _bus = BusModel(next.bus);
      if (!identical(oldTrip, trip)) oldTrip.detach();
      _attachRecorders(next);
      _attachViews();
      _sourceError = null;
      settings.sources = config;
      notifyListeners();
      // Let dependents rebuild onto the new bus before the old one goes.
      WidgetsBinding.instance.addPostFrameCallback((_) => oldBus.dispose());
    } on Object {
      // Failed before the new backend took over: nothing else will ever
      // dispose it (or the commands it claimed).
      if (!adopted) unawaited(next.dispose());
      rethrow;
    } finally {
      _switching = false;
    }
  }

  @override
  void dispose() {
    homeKey?.removeListener(goHome);
    registry.removeListener(_registryChanged);
    settings.removeListener(_syncClock);
    settings.removeListener(_syncTripKeep);
    settings.removeListener(notifyListeners);
    sound?.dispose();
    homeLayout.dispose();
    faultLog.dispose();
    // Flushes samples and saves the open charge's last-seen time.
    sessionLog.dispose();
    controllerStore.dispose();
    powerMonitor.dispose();
    _trip.dispose();
    _simTrip?.dispose();
    trail.dispose();
    sky.dispose();
    weather.dispose();
    _noticeProducers.dispose();
    notices.dispose();
    _bus.dispose();
    _media.dispose();
    _wifi?.dispose();
    phoneBluetooth?.dispose();
    offlineMaps.dispose();
    _simWifi?.dispose();
    _simMedia?.dispose();
    _albumArt?.dispose();
    unawaited(_backend.dispose());
    super.dispose();
  }
}

/// Provides the [DashController] (and its [BusModel] via [BusScope]).
class DashScope extends InheritedNotifier<DashController> {
  const DashScope(
      {super.key, required DashController controller, required super.child})
      : super(notifier: controller);

  static DashController of(BuildContext context) {
    final s = context.dependOnInheritedWidgetOfExactType<DashScope>();
    assert(s != null, 'no DashScope above this widget');
    return s!.notifier!;
  }

  /// Without subscribing to changes (for callbacks).
  static DashController read(BuildContext context) {
    final s = context.getInheritedWidgetOfExactType<DashScope>();
    assert(s != null, 'no DashScope above this widget');
    return s!.notifier!;
  }
}

extension DashContext on BuildContext {
  DashController get dash => DashScope.of(this);
  DashController get dashRead => DashScope.read(this);
}

/// Builds the registry entry [appId] for the content pane. Every app is
/// available whether parked or moving (owner decision 2026-10-17). The
/// built-in Charging pane (and nothing else) gets the
/// charger command port through a [ChargerCommandScope]; every other pane,
/// and later every mini app, sees the bus and read-only views only.
class AppHost extends StatelessWidget {
  const AppHost({super.key, required this.appId});
  final String appId;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final app = dash.registry[appId]!;
    final child = app.pane(context);
    if (app.id != kChargingAppId) return child;
    return ChargerCommandScope._(port: dash._commands, child: child);
  }
}

/// The charger command port, provided only around the built-in Charging
/// pane by [AppHost].
class ChargerCommandScope extends InheritedWidget {
  const ChargerCommandScope._({required this.port, required super.child});

  final ChargerCommandPort port;

  /// Null outside the Charging pane.
  static ChargerCommandPort? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ChargerCommandScope>()?.port;

  @override
  bool updateShouldNotify(ChargerCommandScope old) =>
      !identical(port, old.port);
}
