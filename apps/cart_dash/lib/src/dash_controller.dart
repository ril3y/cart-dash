import 'dart:async';

import 'package:cart_ble/cart_ble.dart' show ChargerBle;
import 'package:cart_core/cart_core.dart';
import 'package:cart_log/cart_log.dart';
import 'package:cart_setup/cart_setup.dart';
import 'package:flutter/widgets.dart';
import 'package:media_source/media_source.dart';

import 'backend.dart';
import 'bluetooth/phone_bluetooth.dart';
import 'builtins.dart';
import 'bus_model.dart';
import 'cart_profile.dart';
import 'control/notice_center.dart';
import 'control/notice_producers.dart';
import 'control/notice_route.dart';
import 'controller/controller_store.dart';
import 'controller/power_monitor.dart';
import 'faults/fault_log.dart';
import 'head_unit/audio/sound_sync.dart';
import 'head_unit/head_unit.dart';
import 'lighting/darkness.dart';
import 'lighting/lighting_auto_settings.dart';
import 'lighting/lighting_automation.dart';
import 'lighting/sensing.dart';
import 'log/cart_setup_defaults.dart';
import 'log/pack_state_carry.dart';
import 'log/session_log.dart';
import 'map/location_trail.dart';
import 'map/map_tiles.dart';
import 'map/offline/offline_maps.dart';
import 'media/album_art.dart';
import 'media/volume_limit.dart';
import 'messages/message_alerts.dart';
import 'messages/message_settings.dart';
import 'messages/message_speech.dart';
import 'registry.dart';
import 'relay/relay_store.dart';
import 'settings.dart';
import 'setup/apply_result.dart';
import 'setup/setup_compatibility.dart';
import 'setup/setup_profile.dart';
import 'sky/sky_context.dart';
import 'time/clock_check.dart';
import 'time/wall_clock.dart';
import 'time/zone_sync.dart';
import 'trip/trip_tracker.dart';
import 'weather/weather_service.dart';
import 'widgets/home_layout.dart';
import 'wifi/wifi_source.dart';

/// Builds an UNSTARTED backend; the controller starts it once the previous
/// one has stopped.
typedef BackendFactory = DashBackend Function(SourceConfig config);

/// Builds an unstarted backend for the supplied pack model and writer.
typedef SetupBackendFactory = DashBackend Function(
    SourceConfig config, CartProfile profile, SessionLog log, CartSetup setup);

/// Import charges the cart's devices recorded themselves (the charger's
/// own history). On since 2026-12-15 (owner): each read also measures the
/// charger's clock, and a record is only matched to a dash charge, or
/// called missed, when such a check covers it; otherwise it stays
/// unresolved. Tests may switch it off.
bool kChargeHistoryImport = true;

/// The one built-in app that receives the charger command port.
const String kChargingAppId = 'builtin.charging';

/// The one built-in app (with its Home widget) that receives the accessory
/// command port ...
const String kLightingAppId = 'builtin.lighting';

/// ... the one that receives the mesh message port (the Messages app,
/// docs/specs/2026-10-27-messages-app.md) ...
const String kMessagesAppId = 'builtin.messages';

/// ... and the Settings page that receives the relay box admin port.
const String kRelayBoxPage = 'relaybox';

/// Built-in ids the shell itself navigates to.
const String kHomeAppId = 'builtin.home';
const String kSettingsAppId = 'builtin.settings';
const String kControllerAppId = 'builtin.controller';
const String kMediaAppId = 'builtin.media';

/// App state: the backend (one CartCore), its bus model, the trip meter,
/// the media source, settings, the app registry, which app is open in the
/// content pane and which Settings page.
class DashController extends ChangeNotifier {
  DashController({
    required DashBackend backend,
    required this.settings,
    required this.registry,
    required CartProfile profile,
    this.headUnit,
    this.volumeLimit,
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
    ClockCheck? clockCheck,
    NoticeCenter? notices,
    PrefsRelayStore? relayStore,
    LightingAutoSettings? lightingAuto,
    SensedLights? sensedLights,
    DarknessSource? darkness,
    MessageSettings? messageSettings,
    MessageSpeech? speech,
    this.homeKey,
    this.backendFactory,
    this.setupBackendFactory,
    this.setupCompatibility = packSetupCompatibility,
    this.storageIssue,
    CartSetup? activeSetup,
    int? activeSetupRevision,
    DateTime Function()? clock,
    String? initialApp,
    String? initialSettingsPage,
  })  : _profile = profile,
        _activeSetup = activeSetup,
        _activeRevision = activeSetupRevision ??
            (activeSetup == null
                ? 0
                : sessionLog?.store.committedSetup()?.rev ?? 0),
        _backend = backend,
        _commands = backend.claimChargerCommands(),
        _accessories = backend.claimAccessoryCommands(),
        _mesh = backend.claimMeshMessages(),
        _admin = backend.claimBoxAdmin(),
        _driveModes = backend.claimDriveModes(),
        _relayStatus = backend.relayStatus,
        relayStore = relayStore ?? PrefsRelayStore.memory(),
        lightingAutoSettings = lightingAuto ?? LightingAutoSettings.memory(),
        sensedLights =
            sensedLights ?? SensedLights(settings: SensingSettings.memory()),
        _darkness = darkness,
        messageSettings = messageSettings ?? MessageSettings.memory(),
        speech = speech ?? const NoMessageSpeech(),
        _bus = BusModel(backend.bus,
            controllerSocFallback: profile.battery.chemistry.isKnown),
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
        clockCheck =
            clockCheck ?? ClockCheck(headUnit?.systemTime(), systemNow: clock),
        notices = notices ?? NoticeCenter.memory(clock: clock),
        now = clock ?? DateTime.now,
        _trip =
            trip ?? TripTracker.memory(tripConfigFor(profile), clock: clock),
        _simTrip = simTrip,
        faultLog = faultLog ?? FaultLog.memory(clock: clock),
        _sessionLog = sessionLog ??
            SessionLog.memory(
              clock: clock,
              invertPackCurrent: profile.invertPackCurrent,
            ),
        controllerStore = controllerStore ?? ControllerStore.memory(),
        powerMonitor = PowerMonitor(clock: clock) {
    this.sky = sky ?? SkyContext(clock: this.clockCheck.now);
    _attachRecorders(backend);
    _followRelay(backend);
    messageAlerts.attach(_mesh);
    _syncTripKeep();
    settings.addListener(_syncTripKeep);
    backend.start();
    this.sensedLights.settings.addListener(notifyListeners);
    _attachViews();
    _current = initialApp ?? kHomeAppId;
    if (!registry.isEnabled(_current)) _current = registry.enabled.first.id;
    _settingsPage = initialSettingsPage;
    registry.addListener(_registryChanged);
    // A turned-off app is quiet: its notices are hidden and Messages
    // alerts nothing.
    this.notices.hide = _noticeHidden;
    messageAlerts.appEnabled = registry.isEnabled(kMessagesAppId);
    // Before notifyListeners, so listeners see the new zone.
    _syncClock();
    settings.addListener(_syncClock);
    settings.addListener(notifyListeners);
    homeKey?.addListener(goHome);
    _followClock();
    zoneSync = ZoneSync(
      settings: settings,
      weather: this.weather,
      // A real fix only: a simulated position never moves the clock.
      liveFix: () => _bus[Keys.gpsLat]?.quality == SignalQuality.live,
      system: headUnit?.systemTime(),
      notices: notices,
    );
  }

  /// The time zone from GPS (the dash's clock and the head unit's zone).
  late final ZoneSync zoneSync;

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
    sessionLog.attach(backend.bus,
        history: kChargeHistoryImport ? backend.historySources : const []);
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
    _reportComposition();
    _reportedAcc = _bus[Keys.bodyAcc];
    _bus.addListener(_watchAccHealth);
    _bus.addListener(_watchPlug);
    _parkedFixes.clear();
    _gpsParkingTimer?.cancel();
    if (_activeSetup?.controller.kind == ControllerKind.none) {
      _bus.addListener(_observeParkedGps);
      // Identical GPS readings refresh their timestamps without waking a
      // bus subscriber. Sample those as well as changed positions.
      _gpsParkingTimer = Timer.periodic(
          const Duration(seconds: 1), (_) => _observeParkedGps());
    }
    // Lighting's automations follow the bus (and the sun's position).
    _bus.addListener(_tickLighting);
    _tickLighting();
  }

  Signal? _reportedAcc;

  void _watchAccHealth() {
    final acc = _bus[Keys.bodyAcc];
    if (identical(_reportedAcc, acc)) return;
    _reportedAcc = acc;
    _reportComposition();
  }

  void _reportComposition() {
    const key = 'setup.devices';
    final issues = _backend.compositionIssues;
    if (issues.isEmpty) {
      if (notices.byKey(key) != null) notices.removeKey(key);
      return;
    }
    notices.post(
        kind: 'setup',
        severity: NoticeSeverity.attention,
        title: 'Cart hardware unavailable',
        body: issues.join('\n'),
        dedupeKey: key,
        sticky: true);
  }

  /// Lighting › Automatic.
  final LightingAutoSettings lightingAutoSettings;

  /// Lighting settings › Sensing: the headlight input and its choices.
  final SensedLights sensedLights;
  final DarknessSource? _darkness;

  /// Lighting's per-light rules (relay spec §3 "Automations"): the same
  /// commands a tap would send, through the accessory port. Dark is dusk
  /// to dawn where the cart is.
  late final LightingAutomation lightingAuto = LightingAutomation(
    port: () => _accessories,
    bus: () => _backend.bus,
    settings: lightingAutoSettings,
    darkness: _darkness ?? SunDarkness(() => sky.fix),
    clock: now,
  );

  bool _ticking = false;

  void _tickLighting() {
    if (_ticking || _switching || sourcesDisconnected) return;
    _ticking = true;
    unawaited(lightingAuto.tick().whenComplete(() => _ticking = false));
  }

  /// The charger's AC state last seen fresh (stale readings are skipped, so a
  /// link blip during a charge doesn't count as plugging in again).
  bool? _pluggedSeen;

  /// Like a Tesla: plugging the live charger in while the head unit is on
  /// brings up Charging. Only on the change to plugged (and at start-up if
  /// already charging), never again until it is unplugged and replugged.
  void _watchPlug() {
    if (_switching || sourcesDisconnected) return;
    final b = _bus;
    final lester = _backend.hasChargerLink;
    final key = lester ? Keys.chargerAcPresent : Keys.batteryPlugged;
    if (b.stale(key)) return;
    final now = b.flag(key);
    if (now == null) return;
    final was = _pluggedSeen;
    _pluggedSeen = now;
    if (now &&
        was != true &&
        (lester
            ? _backend.config.charger == SourceMode.live
            : b[key]?.quality == SignalQuality.live) &&
        registry.isEnabled(kChargingAppId) &&
        _current != kChargingAppId) {
      open(kChargingAppId);
    }
  }

  /// Settings › Trips: how far a trip must go to be kept.
  void _syncTripKeep() => sessionLog.tripKeepMeters = settings.tripKeepMeters;

  /// Points every wall-clock label at the owner's zone and 12/24 h choice.
  void _syncClock() => displayClock = WallClock(
        zoneId: settings.effectiveTimeZone,
        use24h: settings.use24h,
      );

  final DashSettings settings;
  final AppRegistry registry;
  CartProfile _profile;
  CartProfile get profile => _profile;
  final SetupBackendFactory? setupBackendFactory;
  final String? Function(CartSetup current, CartSetup candidate)
      setupCompatibility;

  /// Why this run uses temporary history and the bundled cart setup.
  final String? storageIssue;
  CartSetup? _activeSetup;
  CartSetup? get activeSetup => _activeSetup;
  int _activeRevision;
  int get setupRevision => _activeRevision;
  bool _applyingSetup = false;
  final BackendFactory? backendFactory;

  /// The head unit Cart Dash detected at start-up (null in tests that don't
  /// set one). Read-only: shown in Settings › About.
  final HeadUnit? headUnit;

  /// The owner's maximum volume over the head unit's (Sound app); null
  /// where the unit has no volume Cart Dash can set.
  final LimitedVolume? volumeLimit;

  /// The head unit's sound settings kept in line with the owner's profile
  /// (Settings › Sound); null = the unit has none.
  final SoundSync? sound;
  final DateTime Function() now;

  final MediaSource _media;
  final MediaSource? _simMedia;
  final AlbumArtService? _albumArt;
  TripTracker _trip;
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
  SessionLog _sessionLog;
  SessionLog get sessionLog => _sessionLog;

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
  late final SkyContext sky;

  /// Forecast and official alerts for where the cart is (Weather app, its
  /// widgets, the status-bar alert and the alert banner).
  final WeatherService weather;

  /// Whether the system clock is right (against the unit's hardware
  /// clock), and the real time for weather and tides.
  final ClockCheck clockCheck;
  AppLifecycleListener? _clockLife;

  void _followClock() {
    clockCheck
      ..addListener(_clockChanged)
      ..start();
    // Back from the background (or the screen off): check again.
    _clockLife = AppLifecycleListener(onResume: clockCheck.resumed);
  }

  /// A notice while the system clock is off, removed once it is right.
  void _clockChanged() {
    sky.update();
    const key = 'clock.off';
    if (clockCheck.quality != ClockQuality.off) {
      if (clockCheck.lost) {
        // Right at the last check, but not checked since (a unit with a
        // hardware clock that has stopped answering).
        notices.post(
          kind: 'clock',
          severity: NoticeSeverity.attention,
          title: 'Clock not checked',
          body: "The head unit's hardware clock hasn't answered lately, so "
              'the time weather and tides use may be off.',
          dedupeKey: key,
        );
      } else if (notices.byKey(key) != null) {
        notices.removeKey(key);
      }
      return;
    }
    final d = clockCheck.skew;
    notices.post(
      kind: 'clock',
      severity: NoticeSeverity.attention,
      title: 'Clock is ${skewText(d)} ${d.isNegative ? 'behind' : 'ahead'}',
      body: "The head unit's clock stopped while the cart was off. Weather "
          'and tides use its hardware clock meanwhile; connect to Wi-Fi '
          'with internet to set it.'
          '${clockCheck.verified ? '' : " The hardware clock hasn't "
              'answered lately, so their time may be off too.'}',
      dedupeKey: key,
    );
  }

  /// Cart Dash's own notifications (the Control Center's list and the
  /// top-bar badge), posted by [NoticeProducers] from the sources above.
  final NoticeCenter notices;
  late final NoticeProducers _noticeProducers = NoticeProducers(notices);

  void _attachNotices() => _noticeProducers.attach(
        bus: _bus,
        hasChargerLink: _backend.hasChargerLink,
        liveControllerCable: _backend.config.excar == SourceMode.live &&
            _activeSetup?.controller.kind != ControllerKind.none,
        weather: weather,
        faultLog: faultLog,
        sessionLog: sessionLog,
        media: media,
        wifi: wifi,
      );

  DashBackend _backend;

  /// Claimed from the backend; only [AppHost] hands it on, and only to the
  /// built-in Charging pane (through [ChargerCommandScope]).
  ChargerCommandPort _commands;

  /// The relay box ports, claimed once per backend like [_commands]:
  /// accessories to Lighting and its Home widget, messages to Messages,
  /// admin to Settings › Relay box (each through its own scope).
  AccessoryCommandPort _accessories;
  MeshMessagePort _mesh;
  BoxAdminPort _admin;

  /// Drive modes, claimed once per backend; only the Controller pane gets
  /// it ([DriveModeScope]).
  DriveModeService _driveModes;

  /// The current drive-mode service, for the parked-test probe's operator
  /// command (built in only with the probe test gate; never the UI).
  DriveModeService get probeDriveModes => _driveModes;

  /// The relay box's binding, map and override (Settings › Relay box).
  final PrefsRelayStore relayStore;

  /// Messages › Settings: quick replies, the chime, waking for a DM.
  final MessageSettings messageSettings;

  /// Hear (text to speech) and the DM chime.
  final MessageSpeech speech;

  /// The Messages alert policy: the banner over the pane, the chime, waking
  /// the screen, Control Center notices (docs/specs/2026-10-27-messages-
  /// app.md §7). Built-in shell code only; it holds the message port.
  late final MessageAlerts messageAlerts = MessageAlerts(
    settings: messageSettings,
    notices: notices,
    speech: speech,
    clock: now,
    openMessages: (section) => open(kMessagesAppId, section: section ?? ''),
  );

  /// The Messages composer beside the stage asked for the full width while
  /// its keyboard is up (a 10-key row needs it); cleared on send or hide.
  bool _composeWide = false;
  bool get composeWide => _composeWide;
  void setComposeWide(bool on) {
    if (on == _composeWide) return;
    _composeWide = on;
    notifyListeners();
  }

  RelayStatus _relayStatus;
  StreamSubscription<RelayStatus>? _relaySub;

  /// The relay box as last reported (read-only: the status bar, notices).
  RelayStatus get relayStatus => _relayStatus;

  /// "All lights off" as one action, for Lighting's header, the Control
  /// Center tile and, later, a physical button: every light function off
  /// (never aux, horn or garage), a tap parked and a hold moving.
  late final LightsOffAction lightsOff = LightsOffAction._(this);

  void _lightsOffChanged() => notifyListeners();

  void _followRelay(DashBackend backend) {
    unawaited(_relaySub?.cancel());
    _relayStatus = backend.relayStatus;
    _noticeProducers.onRelayStatus(_relayStatus);
    _relaySub = backend.relayStatusChanges.listen((s) {
      _relayStatus = s;
      _noticeProducers.onRelayStatus(s);
      notifyListeners();
    });
  }

  BusModel _bus;
  bool _switching = false;
  bool get switchingSources => _switching;
  SourceConfig? _disconnectedTarget;
  bool get sourcesDisconnected => _disconnectedTarget != null;
  bool _backendStopped = false;
  bool _oldStopUncertain = false;
  bool _restartRequired = false;
  bool get sourceRestartRequired => _restartRequired;
  bool _disposed = false;
  Future<void>? _stopping;
  SourceConfig? _previousConfig;
  Future<void> usePreviousSources() =>
      applySources(_previousConfig ?? _backend.config);

  bool _releasedBeforeStop = false;
  DashBackend? _cleanupSource;

  Future<void> retrySources() =>
      applySources(_disconnectedTarget ?? _backend.config);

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
      (registry.wantsFocus(_current) ||
          _composeWide && _current == kMessagesAppId) &&
      !(_current == kSettingsAppId && _settingsPage == 'display');

  /// The open app asks for the whole screen ([AppEntry.fullScreen]) and the
  /// owner hasn't turned its focus off (then it stays beside the stage);
  /// the shell still falls back to [focusLayout] while the cart moves.
  bool get fullScreenApp => focusLayout && registry.wantsFullScreen(_current);

  /// Home is in edit mode (long-press a widget, or Settings › Home).
  bool get editingHome => _editingHome;

  /// A page with unsaved work (Settings › Relay box's draft map), asked
  /// before the open app or Settings page changes. Returns true to let the
  /// change happen now; false when it took over (a "Save changes?" prompt)
  /// and will call `proceed` itself if the owner goes on. The page clears
  /// it when it goes.
  bool Function(VoidCallback proceed)? leaveGuard;

  /// Whether [leaveGuard] holds back a change; [retry] redoes it once the
  /// page lets go.
  bool _heldBack(VoidCallback retry) {
    final g = leaveGuard;
    if (g == null) return false;
    return !g(() {
      if (identical(leaveGuard, g)) leaveGuard = null;
      retry();
    });
  }

  /// Opens Home in edit mode.
  void editHome() {
    if (_heldBack(editHome)) return;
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
    if ((id != _current || page != _settingsPage) &&
        _heldBack(() => open(id, section: section))) {
      return;
    }
    _current = id;
    if (id != kMessagesAppId) _composeWide = false;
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
    if ((_current != kSettingsAppId || page != _settingsPage) &&
        _heldBack(() => openSettings(page, backTo))) {
      return;
    }
    _current = kSettingsAppId;
    _settingsPage = page;
    _settingsBackApp = backTo;
    _section = null;
    _editingHome = false;
    notifyListeners();
  }

  void _registryChanged() {
    if (!registry.isEnabled(_current)) _current = kHomeAppId;
    messageAlerts.appEnabled = registry.isEnabled(kMessagesAppId);
    notices.visibilityChanged();
    notifyListeners();
  }

  /// A notice that would open a turned-off app is hidden (the owner's
  /// rule: off is off, weather warnings included). Settings and system
  /// notices have no app and always show.
  bool _noticeHidden(CartNotice n) {
    final route = n.route;
    final app = route == null ? null : NoticeRoute.appOf(route);
    return app != null && registry[app] != null && !registry.isEnabled(app);
  }

  /// Commits a validated local draft. The preflight is read-only; the store
  /// checks the same receipt and revision again inside the commit.
  Future<SetupApplyResult> applyCartSetup(
      SetupCommitKind kind, CartSetup candidate,
      {required String opId,
      required int baseRev,
      bool accWiringExplicit = false}) async {
    if (storageIssue != null) {
      return const SetupApplyResult(SetupApplyStatus.blocked,
          reason:
              'Storage unavailable. Restart Cart Dash when storage is available.');
    }
    final request = SetupRequest(
        opId: opId,
        kind: kind,
        baseRev: baseRev,
        setup: candidate.toJson(),
        explicitFields: {if (accWiringExplicit) SetupChange.accWiring.name},
        calibration: setupCalibration(candidate),
        wallAt: now(),
        wallTrusted: clockCheck.confirmed);
    if (_disposed || _applyingSetup || _switching) {
      return const SetupApplyResult(SetupApplyStatus.blocked,
          reason: 'Another operation is in progress.');
    }
    final oldLog = sessionLog;
    final store = oldLog.store;
    SetupReceipt? committed;
    SessionLog? nextLog;
    TripTracker? nextTrip;
    _applyingSetup = true;
    try {
      final replay = store.preflightSetup(request);
      if (replay != null) {
        return SetupApplyResult(
            _restartRequired
                ? SetupApplyStatus.restartRequired
                : SetupApplyStatus.applied,
            receipt: replay);
      }
      if (_restartRequired || sourcesDisconnected) {
        throw const SetupBlocked(
            'Reconnect data sources before changing the setup.');
      }
      final current = _activeSetup;
      if (current == null || kind == SetupCommitKind.initialize) {
        throw const SetupBlocked('The current cart setup is unavailable.');
      }
      if (baseRev != _activeRevision) {
        return const SetupApplyResult(SetupApplyStatus.stale,
            reason: 'Restart Cart Dash to load the saved setup.');
      }
      final effect = classifyPackSetup(kind, current.toJson(), request.setup);
      final incompatible = setupCompatibility(current, candidate);
      if (incompatible != null) throw SetupBlocked(incompatible);
      _requireStationary();
      final nextProfile = cartProfileForSetup(profile, candidate);
      final rebuildDevices = classifySetupChange(current, candidate).any(
          (change) => change.restartsLinks || change == SetupChange.accWiring);
      if ((rebuildDevices ||
              kind == SetupCommitKind.replacePack ||
              effect.startsEpoch ||
              effect.reprojects) &&
          setupBackendFactory == null) {
        throw const SetupBlocked(
            'This backend cannot activate a new pack setup.');
      }
      // Synchronous checkpoints: no bus callback or trip tick can run
      // between the motion check, estimator checkpoint and commit.
      oldLog.flushForSetupCommit();
      _trip.checkpointForSetup();
      _backend.checkpointBattery();
      final receipt = store.writeUnder(oldLog.writer.held,
          () => store.commitSetup(request, classifyPackSetup));
      committed = receipt;
      if (receipt.replayed) {
        return SetupApplyResult(SetupApplyStatus.applied, receipt: receipt);
      }
      if (!rebuildDevices &&
          receipt.projection == oldLog.writer.held.projection &&
          receipt.epochSeq == oldLog.writer.held.epochSeq) {
        _profile = nextProfile;
        _activeSetup = candidate;
        _activeRevision = receipt.rev;
        if (current.charger.bleName != candidate.charger.bleName) {
          await chargerBle?.activateCommittedTarget(
              candidate.charger.bleId, candidate.charger.bleName);
        }
        _trip.updateConfig(profile);
        _simTrip?.updateConfig(profile);
      } else {
        nextLog = oldLog.replacement();
        if (nextLog.writer.held.projection != receipt.projection ||
            nextLog.writer.held.epochSeq != receipt.epochSeq) {
          throw StateError(
              'The committed setup changed again before activation.');
        }
        nextTrip = TripTracker.load(nextLog.writer, tripConfigFor(nextProfile),
            clock: now);
        await _switchSources(_backend.config, replacement: (
          log: nextLog,
          trip: nextTrip,
          profile: nextProfile,
          setup: candidate,
          revision: receipt.rev
        ));
        if (_disposed ||
            sourcesDisconnected ||
            _sourceError != null ||
            !identical(sessionLog, nextLog)) {
          throw StateError(
              _sourceError ?? 'Runtime replacement was interrupted.');
        }
      }
      return SetupApplyResult(SetupApplyStatus.applied, receipt: receipt);
    } on Object catch (e) {
      if (committed != null) {
        // Finish shutdown before finally releases the replacement resources.
        // ignore: unnecessary_await_in_return
        return await _setupActivationFailed(committed, e);
      }
      return switch (e) {
        SetupConflict() =>
          SetupApplyResult(SetupApplyStatus.stale, reason: e.toString()),
        OpIdReused() =>
          SetupApplyResult(SetupApplyStatus.blocked, reason: e.toString()),
        SetupBlocked() =>
          SetupApplyResult(SetupApplyStatus.blocked, reason: e.reason),
        _ => SetupApplyResult(SetupApplyStatus.failed, reason: e.toString()),
      };
    } finally {
      if (nextLog != null && !identical(sessionLog, nextLog)) {
        nextTrip?.dispose();
        nextLog.dispose(closeStore: false);
      }
      _applyingSetup = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<SetupApplyResult> _setupActivationFailed(
      SetupReceipt receipt, Object e) async {
    _restartRequired = true;
    _disconnectedTarget = _backend.config;
    _sourceError = 'Setup saved. Restart to activate it. $e';
    if (!_disposed) {
      lightingAuto.cancelPendingTick();
      messageAlerts.attach(null);
      if (!_backendStopped && !_oldStopUncertain) {
        try {
          await (_stopping = _backend.dispose());
          _backendStopped = true;
        } on Object catch (stopError) {
          _sourceError = '$_sourceError Shutdown failed: $stopError';
        } finally {
          _stopping = null;
        }
      }
    }
    return SetupApplyResult(SetupApplyStatus.restartRequired,
        receipt: receipt, reason: _sourceError);
  }

  Timer? _gpsParkingTimer;
  final _parkedFixes = <({DateTime at, double lat, double lon})>[];
  static const _parkWindow = Duration(seconds: 10);

  bool _observeParkedGps() {
    final bus = _backend.bus, at = now();
    final fix = bus.latest(Keys.gpsFix), lat = bus.latest(Keys.gpsLat);
    final lon = bus.latest(Keys.gpsLon), speed = bus.latest(Keys.gpsSpeedMph);
    final freshFor = Keys.spec(Keys.gpsSpeedMph)!.maxAge!;
    final stamp = speed?.timestamp;
    final y = lat?.asDouble, x = lon?.asDouble, mph = speed?.asDouble;
    if (fix == null ||
        fix.quality != SignalQuality.live ||
        fix.value != true ||
        fix.timestamp.isAfter(at) ||
        stamp == null ||
        stamp.isAfter(at) ||
        at.difference(stamp) >= freshFor ||
        lat?.quality != SignalQuality.live ||
        lon?.quality != SignalQuality.live ||
        speed?.quality != SignalQuality.live ||
        lat?.timestamp != stamp ||
        lon?.timestamp != stamp ||
        lat?.source != fix.source ||
        lon?.source != fix.source ||
        speed?.source != fix.source ||
        y == null ||
        !y.isFinite ||
        y.abs() > 90 ||
        x == null ||
        !x.isFinite ||
        x.abs() > 180 ||
        mph == null ||
        !mph.isFinite ||
        mph.abs() >= 1) {
      _parkedFixes.clear();
      return false;
    }
    // gps.fix is stamped when the receiver reacquires its fix. A loss and
    // recovery between dashboard ticks still breaks the evidence window.
    if (_parkedFixes.isNotEmpty &&
        (fix.timestamp.isAfter(_parkedFixes.last.at) ||
            stamp.isBefore(_parkedFixes.last.at) ||
            stamp.difference(_parkedFixes.last.at) >= freshFor)) {
      _parkedFixes.clear();
    }
    final cutoff = stamp.subtract(_parkWindow);
    while (_parkedFixes.length >= 2 && !_parkedFixes[1].at.isAfter(cutoff)) {
      _parkedFixes.removeAt(0);
    }
    if (_parkedFixes.any((p) => haversineM(p.lat, p.lon, y, x) > 10)) {
      _parkedFixes.clear();
    }
    if (_parkedFixes.isEmpty || stamp != _parkedFixes.last.at) {
      _parkedFixes.add((at: stamp, lat: y, lon: x));
    }
    final first = _parkedFixes.first;
    if (stamp.difference(first.at) < _parkWindow) return false;
    // A slow roll can fit inside the radius. Reject sustained directional
    // travel; ordinary receiver jitter spends its distance moving back and forth.
    final displacement = haversineM(first.lat, first.lon, y, x);
    if (displacement < 2) return true;
    var distance = 0.0;
    for (var i = 1; i < _parkedFixes.length; i++) {
      final a = _parkedFixes[i - 1], b = _parkedFixes[i];
      distance += haversineM(a.lat, a.lon, b.lat, b.lon);
    }
    return displacement < .8 * distance;
  }

  /// Motion that hides the parked setup editor. A cart without a controller
  /// can still report travel through a fresh, real GPS observation.
  bool get setupMoving {
    if (_bus.moving) return true;
    final fix = _backend.bus.latest(Keys.gpsSpeedMph);
    if (fix == null || fix.quality != SignalQuality.live || fix.isStale) {
      return false;
    }
    final age = now().difference(fix.timestamp);
    final limit = Keys.spec(Keys.gpsSpeedMph)!.maxAge;
    return !age.isNegative &&
        (limit == null || age <= limit) &&
        (fix.asDouble?.abs() ?? 0) > kMovingAboveMph;
  }

  void _requireStationary() {
    final bus = _backend.bus;
    final speed = bus.latest(Keys.speedMph);
    final unit = headUnit, config = _backend.config;
    final liveCart = unit != null &&
        (unit.expectsLiveController ||
            unit.expectsLiveCharger ||
            config.excar != SourceMode.sim ||
            config.charger != SourceMode.sim ||
            config.relay == RelayMode.live);
    final at = now();
    bool current(Signal? s) {
      if (s == null ||
          s.isStale ||
          (liveCart && s.quality != SignalQuality.live)) {
        return false;
      }
      final age = at.difference(s.timestamp), limit = Keys.spec(s.key)?.maxAge;
      return !age.isNegative && (limit == null || age <= limit);
    }

    final gps = bus.latest(Keys.gpsSpeedMph);
    final mph = current(speed) ? speed?.asDouble : null;
    final gpsMph = current(gps) ? gps?.asDouble?.abs() ?? 0 : 0;
    // Walking-speed GPS can be noise while parked. During a live trip,
    // even that much movement keeps its recorder and backend in place.
    final noController = _activeSetup?.controller.kind == ControllerKind.none;
    final parkedGps = noController && _observeParkedGps();
    final gpsMoving = gpsMph > kMovingAboveMph ||
        (!parkedGps &&
            gpsMph > 0 &&
            sessionLog.store.openSession(SessionTypes.trip, sim: false) !=
                null);
    if ((mph != null && (_bus.moving || mph.abs() > 0)) || gpsMoving) {
      throw const SetupBlocked('Park the cart before changing its setup.');
    }
    final state = bus.latest(Keys.batteryState);
    if ((!noController && mph == 0) ||
        parkedGps ||
        (current(state) && state?.value == 'charging')) {
      return;
    }
    throw const SetupBlocked(
        'Waiting for a parked speed reading or charging status.');
  }

  /// Replaces the backend after its predecessor releases the hardware. A
  /// failure before shutdown leaves the current source usable. A failure
  /// after shutdown shows the disconnected screen until an explicit retry.
  Future<void> applySources(SourceConfig config) async {
    if (_applyingSetup) return;
    await _switchSources(config);
  }

  Future<void> _switchSources(SourceConfig config,
      {({
        SessionLog log,
        TripTracker trip,
        CartProfile profile,
        CartSetup setup,
        int revision
      })? replacement}) async {
    if (_switching || _disposed || _restartRequired) return;
    final make = backendFactory;
    if (make == null && setupBackendFactory == null) {
      _sourceError = 'Source switching is not available here';
      notifyListeners();
      return;
    }
    _switching = true;
    notifyListeners();
    DashBackend? candidate;
    var shutdownBegan = sourcesDisconnected;
    try {
      // A driver whose cleanup threw may still own the hardware.
      final cleanup = _cleanupSource;
      if (cleanup != null) {
        await cleanup.dispose();
        _cleanupSource = null;
      }
      if (_disposed) return;
      final nextProfile = replacement?.profile ?? profile;
      final buildSetup = setupBackendFactory;
      final next = candidate = buildSetup == null
          ? make!(config)
          : buildSetup(config, nextProfile, replacement?.log ?? sessionLog,
              replacement?.setup ?? _activeSetup!);
      final old = _backend, oldBus = _bus, oldTrip = trip;
      final commands = next.claimChargerCommands();
      final accessories = next.claimAccessoryCommands();
      final mesh = next.claimMeshMessages();
      final admin = next.claimBoxAdmin();
      final modes = next.claimDriveModes();
      if (!sourcesDisconnected) {
        _releasedBeforeStop = old.chargerReleased;
        _previousConfig = old.config;
      }
      shutdownBegan = true;
      lightingAuto.cancelPendingTick();
      messageAlerts.attach(null);
      if (!_backendStopped) {
        try {
          await (_stopping = old.dispose());
          _backendStopped = true;
        } on Object {
          _oldStopUncertain = old is! RetryableBackendShutdown;
          _restartRequired = _oldStopUncertain;
          rethrow;
        } finally {
          _stopping = null;
        }
      }
      if (_disposed) {
        await next.dispose();
        return;
      }
      if (replacement != null) {
        await chargerBle?.activateCommittedTarget(
            replacement.setup.charger.bleId, replacement.setup.charger.bleName);
      }
      if (_releasedBeforeStop) await next.setChargerReleased(true);
      if (_disposed) {
        await next.dispose();
        return;
      }
      next.start();
      final nextBus = BusModel(next.bus,
          controllerSocFallback: nextProfile.battery.chemistry.isKnown);
      if (replacement != null) {
        final previousTrip = _trip;
        final previousLog = sessionLog;
        _profile = nextProfile;
        _activeSetup = replacement.setup;
        _activeRevision = replacement.revision;
        _sessionLog = replacement.log;
        _trip = replacement.trip;
        _simTrip?.updateConfig(profile);
        previousTrip.dispose();
        previousLog.dispose(closeStore: false);
      }
      _backend = next;
      _backendStopped = false;
      _bus = nextBus;
      WidgetsBinding.instance.addPostFrameCallback((_) => oldBus.dispose());
      _commands = commands;
      _accessories = accessories;
      _mesh = mesh;
      messageAlerts.attach(mesh);
      _admin = admin;
      _driveModes = modes;
      _followRelay(next);
      if (replacement == null && !identical(oldTrip, trip)) oldTrip.detach();
      _attachRecorders(next);
      _attachViews();
      if (replacement != null) settings.attachWatering(sessionLog.writer);
      // All dependents adopted the running backend. A later preference
      // write failure is a settings error; its sources remain usable.
      candidate = null;
      shutdownBegan = false;
      _sourceError = null;
      _disconnectedTarget = null;
      if (replacement == null) settings.sources = config;
    } on Object catch (e) {
      if (shutdownBegan) {
        _disconnectedTarget = config;
        messageAlerts.attach(null);
      }
      _sourceError = '$e'.replaceFirst('Unsupported operation: ', '');
      if (candidate != null) {
        final adopted = identical(candidate, _backend);
        try {
          await candidate.dispose();
          if (adopted) _backendStopped = true;
        } on Object catch (cleanupError) {
          _disconnectedTarget = config;
          if (candidate is RetryableBackendShutdown) {
            if (!adopted) _cleanupSource = candidate;
          } else {
            _restartRequired = true;
            if (adopted) _oldStopUncertain = true;
          }
          _sourceError = '$_sourceError. Cleanup failed: $cleanupError';
        }
      }
    } finally {
      _switching = false;
      if (!_disposed) {
        if (candidate == null && !sourcesDisconnected) _tickLighting();
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    homeKey?.removeListener(goHome);
    unawaited(_relaySub?.cancel());
    registry.removeListener(_registryChanged);
    zoneSync.dispose();
    settings.removeListener(_syncClock);
    settings.removeListener(_syncTripKeep);
    settings.removeListener(notifyListeners);
    sound?.dispose();
    homeLayout.dispose();
    faultLog.dispose();
    // Flushes samples and saves the open charge's last-seen time.
    sessionLog.dispose(closeStore: false);
    controllerStore.dispose();
    powerMonitor.dispose();
    _trip.dispose();
    _simTrip?.dispose();
    trail.dispose();
    sky.dispose();
    weather.dispose();
    _noticeProducers.dispose();
    _gpsParkingTimer?.cancel();
    _bus.removeListener(_tickLighting);
    sensedLights.settings.removeListener(notifyListeners);
    lightingAuto.dispose();
    messageAlerts.dispose();
    _clockLife?.dispose();
    clockCheck
      ..removeListener(_clockChanged)
      ..dispose();
    notices.dispose();
    _bus.dispose();
    _media.dispose();
    _wifi?.dispose();
    phoneBluetooth?.dispose();
    offlineMaps.dispose();
    _simWifi?.dispose();
    _simMedia?.dispose();
    _albumArt?.dispose();
    // The estimator checkpoints during backend shutdown, after the trip and
    // recorder stop. Keep the leased database open through that final write.
    final stopping = <Future<void>>[
      if (_stopping case final alreadyStopping?)
        alreadyStopping
      else if (!_backendStopped && !_oldStopUncertain)
        _backend.dispose(),
      if (_cleanupSource case final cleanup?) cleanup.dispose(),
    ];
    unawaited(Future.wait(stopping).whenComplete(sessionLog.store.close));
    super.dispose();
  }
}

/// Provides the [DashController] (and its [BusModel] via [BusScope]).
class DashScope extends InheritedNotifier<DashController> {
  const DashScope({
    super.key,
    required DashController controller,
    required super.child,
  }) : super(notifier: controller);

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
/// charger command port through a [ChargerCommandScope]; Lighting the
/// accessory port ([AccessoryCommandScope]), Messages the message port
/// ([MeshMessageScope]) and Settings the relay box admin port
/// ([BoxAdminScope]). Every other pane, and later every mini app, sees the
/// bus and read-only views only.
class AppHost extends StatelessWidget {
  const AppHost({super.key, required this.appId});
  final String appId;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final app = dash.registry[appId]!;
    final child = app.pane(context);
    return switch (app.id) {
      kChargingAppId => ChargerCommandScope._(
          port: dash._commands,
          child: child,
        ),
      kLightingAppId => AccessoryCommandScope._(
          port: dash._accessories,
          child: child,
        ),
      kMessagesAppId => MeshMessageScope._(port: dash._mesh, child: child),
      kSettingsAppId => BoxAdminScope._(port: dash._admin, child: child),
      kControllerAppId =>
        DriveModeScope._(service: dash._driveModes, child: child),
      _ => child,
    };
  }
}

/// All lights off (relay spec §8): a narrow action over the accessory port
/// that can only turn light functions off. Its result says
/// [kDashSwitchHint] (and posts a notice) when the ILL input still reads the
/// headlights on: they are wired in parallel with the cart's own switch.
class LightsOffAction {
  LightsOffAction._(this._dash);
  final DashController _dash;

  AccessoryCommandPort get _port => _dash._accessories;

  /// Why it cannot run (the box offline, or no box), or null.
  String? get blockedReason => _port.allLightsOffBlocked;

  /// Moving (or no live speed): a hold instead of a tap.
  bool get needsHold => _port.allLightsOffNeedsHold;

  /// How long the hold must last.
  Duration get holdTime => _port.holdTime;

  Future<AccessoryResult> tap() async => _done(await _port.allLightsOff());

  AccessoryHold beginHold() => _port.beginHold(kAllLightsOff, on: false);

  Future<AccessoryResult> releaseHold(AccessoryHold hold) async =>
      _done(await _port.releaseHold(hold));

  /// The last result in words ("Lights off", the dash-switch hint), for
  /// the Control Center tile; null before the first.
  String? get lastMessage => _last;
  String? _last;

  AccessoryResult _done(AccessoryResult r) {
    _last = r.message ?? (r.ok ? 'Lights off' : "Lights didn't switch");
    _dash._lightsOffChanged();
    // Nothing may relight on its own until the next transition.
    if (r.ok) _dash.lightingAuto.manualAllOff();
    if (r.message == kDashSwitchHint) {
      _dash.notices.post(
        kind: 'relay',
        severity: NoticeSeverity.attention,
        title: kDashSwitchHint,
        body: 'The headlights are wired in parallel with the dash switch, '
            'so Cart Dash cannot turn them off while it is on.',
        route: 'app:$kLightingAppId',
        dedupeKey: 'relay.dashswitch',
      );
    }
    return r;
  }
}

/// Wraps Lighting's Home widget: the accessory port, restricted to the
/// Home-widget surface (guarded accessories refuse it).
class LightingWidgetHost extends StatelessWidget {
  const LightingWidgetHost({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => AccessoryCommandScope._(
        port: HomeWidgetAccessoryPort(context.dash._accessories),
        child: child,
      );
}

/// Wraps the Messages Home widget: the mesh message port, as the pane has
/// it (the widget only reads, and offers Hear).
class MessagesWidgetHost extends StatelessWidget {
  const MessagesWidgetHost({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      MeshMessageScope._(port: context.dash._mesh, child: child);
}

/// The accessory command port, provided only around the built-in Lighting
/// pane and its Home widget.
class AccessoryCommandScope extends InheritedWidget {
  const AccessoryCommandScope._({required this.port, required super.child});

  final AccessoryCommandPort port;

  /// Null outside Lighting and its widget.
  static AccessoryCommandPort? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AccessoryCommandScope>()?.port;

  @override
  bool updateShouldNotify(AccessoryCommandScope old) =>
      !identical(port, old.port);
}

/// The mesh message port, provided only around the Messages app and its
/// Home widget.
class MeshMessageScope extends InheritedWidget {
  const MeshMessageScope._({required this.port, required super.child});

  final MeshMessagePort port;

  static MeshMessagePort? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<MeshMessageScope>()?.port;

  @override
  bool updateShouldNotify(MeshMessageScope old) => !identical(port, old.port);
}

/// The drive-mode service, provided only around the Controller pane (its
/// Mode tab uses it).
class DriveModeScope extends InheritedWidget {
  const DriveModeScope._({required this.service, required super.child});

  final DriveModeService service;

  static DriveModeService? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DriveModeScope>()?.service;

  @override
  bool updateShouldNotify(DriveModeScope old) =>
      !identical(service, old.service);
}

/// The relay box admin port, provided only around Settings (its Relay box
/// page uses it).
class BoxAdminScope extends InheritedWidget {
  const BoxAdminScope._({required this.port, required super.child});

  final BoxAdminPort port;

  static BoxAdminPort? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<BoxAdminScope>()?.port;

  @override
  bool updateShouldNotify(BoxAdminScope old) => !identical(port, old.port);
}

/// [AccessoryCommandPort] for the Lighting Home widget: every command is
/// marked as coming from the widget, so guarded accessories refuse it, and
/// there is no hold (a widget offers taps only).
class HomeWidgetAccessoryPort implements AccessoryCommandPort {
  HomeWidgetAccessoryPort(this._port);
  final AccessoryCommandPort _port;

  static const _from = AccessorySurface.homeWidget;

  @override
  Stream<void> get changes => _port.changes;
  @override
  Stream<String> get toasts => _port.toasts;
  @override
  List<AccessoryConfig> get accessories => _port.accessories;
  @override
  String? unavailableReason(String id) => _port.unavailableReason(id);
  @override
  bool needsHold(String id, {required bool on}) => _port.needsHold(id, on: on);
  @override
  String? blockedReason(
    String id, {
    required bool on,
    AccessorySurface from = _from,
  }) =>
      _port.blockedReason(id, on: on, from: _from);
  @override
  Future<AccessoryResult> set(
    String id, {
    required bool on,
    AccessorySurface from = _from,
  }) =>
      _port.set(id, on: on, from: _from);
  @override
  AccessoryHold beginHold(String id, {required bool on}) =>
      throw StateError('no holds from a Home widget');
  @override
  Future<AccessoryResult> releaseHold(AccessoryHold hold) async =>
      const AccessoryResult(
        AccessoryOutcome.refused,
        'Open Lighting to confirm',
      );
  @override
  Duration get holdTime => _port.holdTime;
  @override
  Future<AccessoryResult> press(String id, {AccessorySurface from = _from}) =>
      _port.press(id, from: _from);
  @override
  Future<void> release(String id) => _port.release(id);
  @override
  String? chip(String id) => _port.chip(id);
  @override
  List<String> get restorable => const [];
  @override
  Future<List<String>> restore() async => const [];
  @override
  String? get allLightsOffBlocked => 'Open Lighting';
  @override
  bool get allLightsOffNeedsHold => false;
  @override
  bool get moving => _port.moving;
  @override
  Future<AccessoryResult> allLightsOff() async =>
      const AccessoryResult(AccessoryOutcome.refused, 'Open Lighting');
  @override
  AccessoryWatch watch() => _port.watch();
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
