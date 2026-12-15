import 'dart:async';
import 'dart:convert';

import 'package:cart_core/cart_core.dart';
import 'package:cart_log/cart_log.dart' show LeasedLogStore, kTripKeepMeters;
import 'package:cart_ui/cart_ui.dart' show ThemePack, ThemeRegistry;
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cart_profile.dart';
import 'head_unit/audio/sound_profile.dart';
import 'info_side.dart';

/// Day/night: auto is night while the headlights are on (`body.lights`, as
/// in a car) or, with them off, from the real civil dusk to civil dawn
/// where the dash knows the sun (a GPS fix now or a saved one), else by a
/// fixed schedule ([kNightFrom] to [kDayFrom] local time); see
/// [autoNight]. Day/night force one.
enum ThemeChoice { auto, day, night }

/// [ThemeChoice.auto]: night with the headlights on; otherwise the sun
/// decides when known ([sunNight]: civil night, the sun more than 6° down),
/// and the fixed schedule only without sun data.
bool autoNight(
        {required bool lights, bool? sunNight, required bool scheduleNight}) =>
    lights || (sunNight ?? scheduleNight);

/// Fixed fallback schedule for [ThemeChoice.auto]: night from 19:00 ...
const int kNightFrom = 19;

/// ... until 07:00.
const int kDayFrom = 7;

/// Night by the fixed schedule at [t] (local time).
bool nightBySchedule(DateTime t) => t.hour >= kNightFrom || t.hour < kDayFrom;

/// Status-bar figures the owner can pin (Settings › Top bar): at most this
/// many fit beside the battery glyph at 1280 px ...
const int kTopBarMax = 3;

/// ... and pack voltage until the owner chooses (ids from `kTopBarStats`).
const List<String> kTopBarDefault = ['pack.voltage'];

/// Settings › Display › Dim when idle: the delays offered (minutes) ...
const List<int> kDimDelays = [1, 5, 10, 20];

/// ... the default ...
const int kDimDelayDefault = 5;

/// ... and the dim levels offered (the share of normal brightness left).
const List<double> kDimLevels = [0.10, 0.20, 0.35];
const double kDimLevelDefault = 0.20;

/// Settings › Display › Full brightness by day: the backlight at night
/// (share of full) until the owner moves the slider after dark.
const double kNightBrightnessDefault = 0.40;

/// ... never below this (the slider's own floor is 2 %; a night level
/// this low is still readable on the K706).
const double kNightBrightnessMin = 0.05;

/// Settings › Trips › "Keep trips longer than": the lengths offered, in
/// metres (100 yd, 250 yd, 500 yd, ½ mi, 1 mi), the default being
/// [kTripKeepMeters] (500 yd) ...
const List<double> kTripKeepChoices = [91.44, 228.6, 457.2, 804.672, 1609.344];

/// ... and the range a saved value is held to (0.05 to 1 mi).
const double kTripKeepMin = 80.4672, kTripKeepMax = 1609.344;

/// Owner settings, persisted with shared_preferences (`settings.v1`).
class DashSettings extends ChangeNotifier {
  DashSettings._(this._prefs, this.defaultColor,
      [this.defaultInfoSide = InfoSide.left, ThemeRegistry? themes])
      : themes = themes ?? ThemeRegistry();

  /// The themes there are to pick from: built in, then theme files
  /// (docs/themes.md).
  final ThemeRegistry themes;

  static const key = 'settings.v1';

  final SharedPreferencesAsync? _prefs;
  final Color defaultColor;

  /// The cart profile's `layout.infoSide`, until the owner picks one.
  final InfoSide defaultInfoSide;

  ThemeChoice _theme = ThemeChoice.auto;
  String _themePack = ThemePack.classic.id;
  Color? _cartColor;
  SourceConfig? _sources;

  /// The saved sources predate the relay box (no `relay` in the file).
  bool _relayUnsaved = false;
  LeasedLogStore? _wateringWriter;
  // Preserve the older build's copy when editing unrelated preferences.
  // Only the initial log migration interprets these rows.
  Object? _legacyWatering;
  List<WateringLog> _watering = const [];
  String? _chargerId;
  String? _chargerName;
  String? _cartName;
  List<String> _topBar = kTopBarDefault;
  String? _timeZone;
  bool _autoTimeZone = true;
  String? _gpsTimeZone;
  bool _use24h = false;
  bool _albumArtOnline = false;
  DateTime? _chargerNoticeAcceptedAt;
  bool _chargerNoticeThisRun = false;
  bool _dimWhenIdle = true;
  int _dimDelayMin = kDimDelayDefault;
  double _dimLevel = kDimLevelDefault;
  bool _brightnessBySun = true;
  Map<String, int> _volumeLimits = const {};
  double _nightBrightness = kNightBrightnessDefault;
  double _tripKeepM = kTripKeepMeters;
  SoundProfile _sound = SoundProfile.flat;
  InfoSide? _infoSide;

  /// In-memory only (tests, goldens).
  factory DashSettings.memory(
      {Color defaultColor = const Color(0xFFFFFFFF),
      ThemeChoice theme = ThemeChoice.auto,
      String themePack = 'classic',
      Color? cartColor,
      SourceConfig? sources,
      List<WateringLog> watering = const [],
      List<String> topBar = kTopBarDefault,
      String? timeZone,
      bool autoTimeZone = true,
      String? gpsTimeZone,
      bool use24h = false,
      bool albumArtOnline = false,
      DateTime? chargerNoticeAcceptedAt,
      bool dimWhenIdle = true,
      int dimDelayMinutes = kDimDelayDefault,
      double dimLevel = kDimLevelDefault,
      bool brightnessBySun = true,
      double nightBrightness = kNightBrightnessDefault,
      double tripKeepMeters = kTripKeepMeters,
      SoundProfile? sound,
      InfoSide defaultInfoSide = InfoSide.left,
      InfoSide? infoSide,
      ThemeRegistry? themes}) {
    return DashSettings._(null, defaultColor, defaultInfoSide, themes)
      .._infoSide = infoSide
      .._theme = theme
      .._themePack = themePack
      .._cartColor = cartColor
      .._sources = sources
      .._watering = watering
      .._topBar = _capTopBar(topBar)
      .._timeZone = timeZone
      .._autoTimeZone = autoTimeZone
      .._gpsTimeZone = gpsTimeZone
      .._use24h = use24h
      .._albumArtOnline = albumArtOnline
      .._chargerNoticeAcceptedAt = chargerNoticeAcceptedAt
      .._dimWhenIdle = dimWhenIdle
      .._dimDelayMin = _capDelay(dimDelayMinutes)
      .._dimLevel = _capLevel(dimLevel)
      .._brightnessBySun = brightnessBySun
      .._nightBrightness = _capNight(nightBrightness)
      .._tripKeepM = _capTripKeep(tripKeepMeters)
      .._sound = sound ?? SoundProfile.flat;
  }

  static Future<DashSettings> load(SharedPreferencesAsync prefs,
      {required Color defaultColor,
      InfoSide defaultInfoSide = InfoSide.left,
      ThemeRegistry? themes}) async {
    final s = DashSettings._(prefs, defaultColor, defaultInfoSide, themes);
    final raw = await prefs.getString(key);
    if (raw != null) {
      try {
        s._fromJson(jsonDecode(raw) as Map<String, dynamic>);
      } on Object catch (e) {
        debugPrint('settings: ignoring unreadable $key: $e');
      }
    }
    return s;
  }

  ThemeChoice get theme => _theme;

  /// The look (Settings › Display › Theme), one of [themes]. An id with no
  /// theme (a theme file removed or refused) shows Classic but is kept, so
  /// the theme comes back when its file does.
  ThemePack get themePack => themes.byId(_themePack);
  set themePack(ThemePack t) {
    _themePack = t.id;
    _changed();
  }

  Color get cartColor => _cartColor ?? defaultColor;

  /// Settings › Display › "Driver info side": the stage, the HUD and
  /// the telltales on this side. The cart profile's side until the owner
  /// picks one; once picked it is saved and a profile change no longer
  /// moves it.
  InfoSide get infoSide => _infoSide ?? defaultInfoSide;
  set infoSide(InfoSide side) {
    _infoSide = side;
    _changed();
  }

  /// Saved source choice, or null = use the --dart-define defaults.
  SourceConfig? get sources => _sources;

  /// [sources] over [defaults]: a choice saved before the relay box existed
  /// has no relay entry, so the relay keeps [defaults]' (live on a wired
  /// cart) rather than reading as off.
  SourceConfig? sourcesOver(SourceConfig defaults) =>
      _relayUnsaved ? _sources?.copyWith(relay: defaults.relay) : _sources;
  List<WateringLog> get watering => _watering;

  /// The owner's name for the cart (status-bar title); null = the
  /// profile's wordmark.
  String? get cartName => _cartName;
  set cartName(String? n) {
    final t = n?.trim();
    _cartName = (t == null || t.isEmpty) ? null : t;
    _changed();
  }

  /// The figures in the status bar, in order (ids from `kTopBarStats`;
  /// unknown ids are kept but not shown). Duplicates drop and the list is
  /// cut to [kTopBarMax].
  List<String> get topBar => _topBar;
  set topBar(List<String> ids) {
    _topBar = _capTopBar(ids);
    _changed();
  }

  /// The IANA zone the dash shows time in (Settings › Time & date); null =
  /// the head unit's system zone.
  String? get timeZone => _timeZone;
  set timeZone(String? id) {
    _timeZone = (id == null || id.isEmpty) ? null : id;
    _changed();
  }

  /// The zone follows GPS (ZoneSync: the weather lookup for the cart's
  /// position names it). Default on; picking a zone by hand turns it off.
  bool get autoTimeZone => _autoTimeZone;
  set autoTimeZone(bool on) {
    if (on == _autoTimeZone) return;
    _autoTimeZone = on;
    _changed();
  }

  /// The last zone GPS gave (saved, so the clock is right before the next
  /// fix); null until the first.
  String? get gpsTimeZone => _gpsTimeZone;
  set gpsTimeZone(String? id) {
    final v = (id == null || id.isEmpty) ? null : id;
    if (v == _gpsTimeZone) return;
    _gpsTimeZone = v;
    _changed();
  }

  /// The zone the dash shows: GPS's while [autoTimeZone] (once known), else
  /// the one picked ([timeZone]); null = the head unit's system zone.
  String? get effectiveTimeZone =>
      _autoTimeZone && _gpsTimeZone != null ? _gpsTimeZone : _timeZone;

  /// Settings › Time & date: a zone picked by hand (null = the system's);
  /// turns [autoTimeZone] off.
  void pickTimeZone(String? id) {
    _autoTimeZone = false;
    timeZone = id;
  }

  /// 24-hour clock (default 12-hour, no AM/PM).
  bool get use24h => _use24h;
  set use24h(bool on) {
    _use24h = on;
    _changed();
  }

  /// Settings › Media › "Look up album art online" (default off): sends
  /// the song's title and artist to the lookup service (iTunes Search).
  bool get albumArtOnline => _albumArtOnline;
  set albumArtOnline(bool on) {
    _albumArtOnline = on;
    _changed();
  }

  /// The charger command notice (live Start / Stop): accepted for good
  /// ("Don't show this again", saved with the date) or for this run only.
  /// Live charger commands stay blocked until one of them is true.
  bool get chargerNoticeAccepted =>
      _chargerNoticeAcceptedAt != null || _chargerNoticeThisRun;

  /// When the notice was accepted with "Don't show this again"; null when
  /// it was not (or was reset).
  DateTime? get chargerNoticeAcceptedAt => _chargerNoticeAcceptedAt;

  /// Accept the notice; [remember] saves it (with [at], default now) so it
  /// is not shown again.
  void acceptChargerNotice({required bool remember, DateTime? at}) {
    _chargerNoticeThisRun = true;
    if (remember) _chargerNoticeAcceptedAt = at ?? DateTime.now();
    _changed();
  }

  /// Settings › Charger › "Show the charger command notice again".
  void resetChargerNotice() {
    _chargerNoticeThisRun = false;
    _chargerNoticeAcceptedAt = null;
    _changed();
  }

  /// Dim the screen when parked and untouched (burn-in / image retention
  /// protection on a dash that sits on Charging for hours). Default on.
  bool get dimWhenIdle => _dimWhenIdle;
  set dimWhenIdle(bool on) {
    _dimWhenIdle = on;
    _changed();
  }

  /// Minutes without a touch, parked, before the screen dims.
  int get dimDelayMinutes => _dimDelayMin;
  set dimDelayMinutes(int m) {
    _dimDelayMin = _capDelay(m);
    _changed();
  }

  /// Share of normal brightness left while dimmed (0.05 to 0.5).
  double get dimLevel => _dimLevel;
  set dimLevel(double l) {
    _dimLevel = _capLevel(l);
    _changed();
  }

  /// The backlight follows the sun (BrightnessDimmer): full from civil
  /// dawn to civil dusk where the dash knows the sun (else the fixed
  /// schedule), [nightBrightness] at night. The Control Center's Dim tile
  /// overrides it until tapped off or the light changes. Default on: the
  /// K706 in the sun needs every bit of its backlight.
  bool get brightnessBySun => _brightnessBySun;
  set brightnessBySun(bool on) {
    if (on == _brightnessBySun) return;
    _brightnessBySun = on;
    _changed();
  }

  /// The backlight at night with [brightnessBySun] (0.05 to 1); the
  /// brightness slider sets it after dark.
  double get nightBrightness => _nightBrightness;
  set nightBrightness(double l) {
    final v = _capNight(l);
    if (v == _nightBrightness) return;
    _nightBrightness = v;
    _changed();
  }

  static double _capNight(double l) =>
      l.isFinite ? l.clamp(kNightBrightnessMin, 1.0) : kNightBrightnessDefault;

  /// The owner's maximum volume on a head unit (its own 0..max scale),
  /// keyed by `HeadUnit.volumeKey`; null = no limit (LimitedVolume).
  int? volumeLimitFor(String key) => _volumeLimits[key];

  /// Sets or clears (null) the limit for [key].
  void setVolumeLimit(String key, int? level) {
    if (_volumeLimits[key] == level) return;
    final next = {..._volumeLimits};
    if (level == null || level <= 0) {
      next.remove(key);
    } else {
      next[key] = level;
    }
    _volumeLimits = Map.unmodifiable(next);
    _changed();
  }

  /// A trip is kept once the cart has gone this far (metres; 0.05 to
  /// 1 mi); shorter key-ons are not logged.
  double get tripKeepMeters => _tripKeepM;
  set tripKeepMeters(double m) {
    _tripKeepM = _capTripKeep(m);
    _changed();
  }

  static double _capTripKeep(double m) =>
      m.isFinite ? m.clamp(kTripKeepMin, kTripKeepMax) : kTripKeepMeters;

  /// The owner's sound, hardware-neutral (docs/specs/head-unit-audio-eq.md);
  /// SoundSync keeps the head unit on it (the Sound app).
  SoundProfile get soundProfile => _sound;
  set soundProfile(SoundProfile p) {
    if (p == _sound) return;
    _sound = p;
    _changed();
  }

  static int _capDelay(int m) => m.clamp(1, 60);
  static double _capLevel(double l) =>
      l.isFinite ? l.clamp(.05, .5) : kDimLevelDefault;

  static List<String> _capTopBar(List<String> ids) =>
      List.unmodifiable(ids.toSet().take(kTopBarMax));

  /// The charger picked in Charging › Scan (BLE device id and its label);
  /// null = none chosen yet (the owner picks one in Charging › Connection).
  String? get chargerId => _chargerId;
  String? get chargerName => _chargerName;

  void setCharger(String? id, String? name) {
    _chargerId = id;
    _chargerName = name;
    _changed();
  }

  set theme(ThemeChoice t) {
    _theme = t;
    _changed();
  }

  set cartColor(Color c) {
    _cartColor = c;
    _changed();
  }

  set sources(SourceConfig? c) {
    _sources = c;
    _relayUnsaved = false;
    _changed();
  }

  /// Attach the active pack's maintenance records on startup or cutover.
  void attachWatering(LeasedLogStore writer) {
    final raw = writer.packState()['watering'];
    final rows = raw == null
        ? const <Map<String, Object?>>[]
        : (jsonDecode(raw) as List).cast<Map<String, Object?>>();
    _watering = [
      for (final row in rows)
        WateringLog(DateTime.parse(row['at'] as String),
            chargeCount: row['chargeCount'] as int?),
    ];
    _wateringWriter = writer;
    notifyListeners();
  }

  /// The confirmation dialog can outlive the pack it was opened for.
  void Function(WateringLog) wateringForCurrentPack() {
    final writer = _wateringWriter;
    return (entry) {
      if (identical(writer, _wateringWriter)) logWatering(entry);
    };
  }

  void logWatering(WateringLog w) {
    final rows = [..._watering, w]..sort((a, b) => a.at.compareTo(b.at));
    _wateringWriter?.putPackState({
      'watering': jsonEncode([
        for (final row in rows)
          {'at': row.at.toIso8601String(), 'chargeCount': row.chargeCount},
      ]),
    });
    _watering = rows;
    notifyListeners();
  }

  void _changed() {
    notifyListeners();
    final p = _prefs;
    if (p != null) unawaited(p.setString(key, jsonEncode(_toJson())));
  }

  Map<String, Object?> _toJson() => {
        'theme': _theme.name,
        if (_legacyWatering != null) 'watering': _legacyWatering,
        if (_themePack != ThemePack.classic.id) 'themePack': _themePack,
        if (_cartColor != null) 'cartColor': hexColor(_cartColor!),
        if (_infoSide != null) 'infoSide': _infoSide!.name,
        if (_sources != null)
          'sources': {
            'charger': _sources!.charger.name,
            'excar': _sources!.excar.name,
            'scenario': _sources!.scenario.name,
            'relay': _sources!.relay.name,
          },
        if (_cartName != null) 'cartName': _cartName,
        'topBar': _topBar,
        if (_timeZone != null) 'timeZone': _timeZone,
        if (!_autoTimeZone) 'autoTimeZone': false,
        if (_gpsTimeZone != null) 'gpsTimeZone': _gpsTimeZone,
        if (_use24h) 'use24h': true,
        'dim': {
          'on': _dimWhenIdle,
          'delayMin': _dimDelayMin,
          'level': _dimLevel,
        },
        if (_volumeLimits.isNotEmpty) 'volumeLimits': _volumeLimits,
        'brightness': {
          'bySun': _brightnessBySun,
          'night': _nightBrightness,
        },
        if (_albumArtOnline) 'albumArtOnline': true,
        if (_tripKeepM != kTripKeepMeters) 'tripKeepM': _tripKeepM,
        'sound': _sound.toJson(),
        if (_chargerId != null)
          'charger': {'id': _chargerId, 'name': _chargerName},
        if (_chargerNoticeAcceptedAt != null)
          'chargerNotice': {
            'acceptedAt': _chargerNoticeAcceptedAt!.toIso8601String()
          },
      };

  void _fromJson(Map<String, dynamic> j) {
    _legacyWatering = j['watering'];
    _theme = ThemeChoice.values.asNameMap()[j['theme']] ?? ThemeChoice.auto;
    _themePack = j['themePack'] as String? ?? ThemePack.classic.id;
    final c = j['cartColor'] as String?;
    if (c != null) _cartColor = parseHexColor(c);
    if (j['infoSide'] case final String side) _infoSide = InfoSide.parse(side);
    final s = j['sources'] as Map<String, dynamic>?;
    if (s != null) {
      // A mode this build does not know (saved by a newer one) drops only
      // the source choice; the rest of the file still loads.
      try {
        _sources = SourceConfig(
          charger: SourceMode.parse(s['charger'] as String),
          excar: SourceMode.parse(s['excar'] as String),
          scenario: SimScenario.parse(s['scenario'] as String),
          relay: RelayMode.parse(s['relay'] as String? ?? 'off'),
        );
        _relayUnsaved = s['relay'] == null;
      } on Object catch (e) {
        debugPrint('settings: ignoring saved sources: $e');
      }
    }
    _cartName = j['cartName'] as String?;
    final top = j['topBar'] as List?;
    if (top != null) _topBar = _capTopBar(top.cast<String>());
    _timeZone = j['timeZone'] as String?;
    _autoTimeZone = j['autoTimeZone'] != false;
    _gpsTimeZone = j['gpsTimeZone'] as String?;
    _use24h = j['use24h'] == true;
    final dim = j['dim'] as Map<String, dynamic>?;
    if (dim != null) {
      _dimWhenIdle = dim['on'] != false;
      if (dim['delayMin'] case final num m) _dimDelayMin = _capDelay(m.round());
      if (dim['level'] case final num l) _dimLevel = _capLevel(l.toDouble());
    }
    if (j['volumeLimits'] case final Map<String, dynamic> limits) {
      _volumeLimits = Map.unmodifiable({
        for (final e in limits.entries)
          if (e.value case final num v when v > 0) e.key: v.round(),
      });
    }
    final bright = j['brightness'] as Map<String, dynamic>?;
    if (bright != null) {
      _brightnessBySun = bright['bySun'] != false;
      if (bright['night'] case final num l) {
        _nightBrightness = _capNight(l.toDouble());
      }
    }
    _albumArtOnline = j['albumArtOnline'] == true;
    if (j['tripKeepM'] case final num m) {
      _tripKeepM = _capTripKeep(m.toDouble());
    }
    final sound = j['sound'];
    // The first slice also saved `control` (an on/off switch, since
    // removed); it is ignored.
    if (sound is Map) _sound = SoundProfile.fromJson(sound);
    final ch = j['charger'] as Map<String, dynamic>?;
    _chargerId = ch?['id'] as String?;
    _chargerName = ch?['name'] as String?;
    final notice = j['chargerNotice'] as Map<String, dynamic>?;
    _chargerNoticeAcceptedAt =
        DateTime.tryParse(notice?['acceptedAt'] as String? ?? '');
  }
}
