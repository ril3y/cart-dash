import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show Offset, Rect, Size;

import 'package:cart_core/cart_core.dart' show Keys;
import 'package:flutter/foundation.dart';

import '../bus_model.dart';
import '../settings.dart';
import 'screen_brightness.dart';

/// Any roll this fast wakes the screen, before the dash counts as moving.
const double kWakeAboveMph = 0.3;

/// A pedal press this far wakes the screen.
const double kWakeThrottlePct = 3;

/// Normal, dimmed, or the minimal screen saver.
enum DimState { awake, dim, saver }

/// The saver follows this long after the screen dims (default: dim at 5
/// min, saver at 20).
const Duration kSaverAfterDim = Duration(minutes: 15);

/// Dev only: `--dart-define=DIM_DELAY_SECONDS=15` dims after 15 s (saver
/// 15 s later), whatever Settings says. 0 (unset) = the owner's delay.
const int kDimDebugSeconds = int.fromEnvironment('DIM_DELAY_SECONDS');

/// Pixel shift while dimmed: the whole shell moves at most this far (px)
/// each way ...
const double kPixelShiftMax = 4;

/// ... one step every this long (one pixel or so at a time).
const Duration kShiftEvery = Duration(seconds: 30);

/// The overlay's black while dimmed when the backlight also drops
/// (Android: the content keeps half its light, then the backlight takes
/// it down to the owner's level) ...
const double kOverlayWithBacklight = 0.5;

/// Pixel-shift offset for [step] (one step per [kShiftEvery]): a slow
/// Lissajous walk, whole pixels, never more than [max] each way.
Offset pixelShift(int step, {double max = kPixelShiftMax}) => Offset(
      (max * math.sin(step * 1.3)).roundToDouble(),
      (max * math.cos(step * 0.7)).roundToDouble(),
    );

/// The screen saver's block (hero SOC, time to full, charge bar, clock) ...
const Size kSaverBlock = Size(600, 360);

/// ... kept at least this far from every screen edge while it drifts.
const double kSaverMargin = 24;

/// The saver block's rect on a [screen] for [step]: always whole on screen.
Rect saverRect(int step, Size screen) {
  final free = Size(
      math.max(0, screen.width - kSaverBlock.width - 2 * kSaverMargin),
      math.max(0, screen.height - kSaverBlock.height - 2 * kSaverMargin));
  final d = saverDrift(step, free);
  return Rect.fromLTWH(
      (screen.width - kSaverBlock.width) / 2 + d.dx,
      (screen.height - kSaverBlock.height) / 2 + d.dy,
      kSaverBlock.width,
      kSaverBlock.height);
}

/// Where the screen saver's block sits for [step]: drifts over the free
/// [area] (the screen less the block), centred at Offset.zero.
Offset saverDrift(int step, Size area) => Offset(
      area.width / 2 * math.sin(step * .37),
      area.height / 2 * math.sin(step * .23 + 1),
    );

/// Burn-in / image-retention protection: dims the dash after
/// [DashSettings.dimDelayMinutes] without a touch while parked, then shows a
/// minimal saver [kSaverAfterDim] later. Never while moving. A touch, any
/// roll (over [kWakeAboveMph], below the "moving" threshold), the pedal
/// (over [kWakeThrottlePct]), a gear change, the key coming on (the
/// controller link connecting), a new fault or alarm, plugging or
/// unplugging the charger, or a charge starting or ending wakes it at once.
///
/// Waking hands the backlight back to the owner's level, so a manual Dim
/// (the Control Center tile) stays dim: only the idle dimming is undone.
///
/// Timers run only between [start] and [stop] (the dim layer's lifetime).
class IdleDim extends ChangeNotifier {
  IdleDim({
    required this.settings,
    this.screen = const NoScreenBrightness(),
    Duration? debugDelay,
  }) : _debugDelay = debugDelay ??
            (kDimDebugSeconds > 0
                // kDimDebugSeconds is a debug knob (0 when shipped).
                // ignore: use_named_constants
                ? const Duration(seconds: kDimDebugSeconds)
                : null) {
    settings.addListener(_settingsChanged);
    _seenSettings = _settingsKey();
  }

  final DashSettings settings;
  final ScreenBrightness screen;
  final Duration? _debugDelay;

  DimState _state = DimState.awake;
  DimState get state => _state;
  bool get awake => _state == DimState.awake;

  /// Why it last woke (debug, tests).
  String? lastWake;

  bool _running = false;
  bool _disposed = false;
  Timer? _dimTimer, _saverTimer;
  BusModel? _bus;

  // Last seen bus facts (null until first seen).
  bool _moving = false;
  String? _gear, _link;
  bool? _ac, _charging;
  Set<String> _codes = const {};
  late Object _seenSettings;

  /// Idle time before dimming.
  Duration get delay =>
      _debugDelay ?? Duration(minutes: settings.dimDelayMinutes);

  /// Idle time before the saver.
  Duration get saverDelay =>
      _debugDelay != null ? _debugDelay * 2 : delay + kSaverAfterDim;

  /// The overlay's black (0..1) for the state now.
  double get overlayOpacity => switch (_state) {
        DimState.awake => 0,
        DimState.saver => 1,
        DimState.dim =>
          screen.supported ? kOverlayWithBacklight : 1 - settings.dimLevel,
      };

  /// Follows [bus] (a new one after a source switch).
  void attach(BusModel bus) {
    if (identical(bus, _bus)) return;
    _bus?.removeListener(_onBus);
    _bus = bus;
    _moving = bus.moving;
    _gear = bus.text(Keys.gear);
    _link = bus.text(Keys.ctrlLink);
    _ac = bus.flag(Keys.chargerAcPresent);
    _charging = bus.flag(Keys.chargerCharging);
    _codes = _faults(bus);
    bus.addListener(_onBus);
    _restart();
  }

  void start() {
    _running = true;
    _restart();
  }

  /// Cancels the timers and hands the backlight back.
  void stop() {
    _running = false;
    _cancel();
    if (!awake) {
      _state = DimState.awake;
      unawaited(screen.restore());
      if (!_disposed) notifyListeners();
    }
  }

  /// A touch anywhere. Returns true when it woke the screen (the dim layer
  /// then swallows that touch, so it never presses what is under it).
  bool touch() {
    final woke = !awake;
    if (woke) {
      wake('touch');
    } else {
      _restart();
    }
    return woke;
  }

  /// Back to normal at once and start the idle wait again.
  void wake(String reason) {
    if (!awake) {
      lastWake = reason;
      _state = DimState.awake;
      unawaited(screen.restore());
      notifyListeners();
    }
    _restart();
  }

  void _onBus() {
    final b = _bus!;
    final moving = b.moving;
    final gear = b.text(Keys.gear);
    final ac = b.flag(Keys.chargerAcPresent);
    final charging = b.flag(Keys.chargerCharging);
    final codes = _faults(b);
    final link = b.text(Keys.ctrlLink);
    final rolling = !b.stale(Keys.speedMph) && b.speedMagnitude > kWakeAboveMph;
    final pedal = !b.stale(Keys.throttlePct) &&
        (b.number(Keys.throttlePct) ?? 0) > kWakeThrottlePct;
    String? why;
    if (moving && !_moving) {
      why = 'moving';
    } else if (rolling && !awake) {
      why = 'rolling';
    } else if (pedal && !awake) {
      why = 'pedal';
    } else if (gear != null && _gear != null && gear != _gear) {
      why = 'gear';
    } else if (link == 'connected' && _link != null && _link != 'connected') {
      why = 'key on';
    } else if (ac != null && _ac != null && ac != _ac) {
      why = ac ? 'plugged in' : 'unplugged';
    } else if (charging != null && _charging != null && charging != _charging) {
      why = charging ? 'charging' : 'charge ended';
    } else if (codes.difference(_codes).isNotEmpty) {
      why = 'fault';
    }
    final stopped = _moving && !moving;
    _moving = moving;
    if (gear != null) _gear = gear;
    if (link != null) _link = link;
    if (ac != null) _ac = ac;
    if (charging != null) _charging = charging;
    _codes = codes;
    if (why != null) {
      wake(why);
    } else if (moving && !awake) {
      wake('moving');
    } else if (stopped) {
      _restart();
    }
  }

  static Set<String> _faults(BusModel b) => {
        for (final c in b.list(Keys.faultCodes)) 'f$c',
        for (final c in b.list(Keys.alarmCodes)) 'a$c',
      };

  Object _settingsKey() =>
      (settings.dimWhenIdle, settings.dimDelayMinutes, settings.dimLevel);

  void _settingsChanged() {
    final k = _settingsKey();
    if (k == _seenSettings) return;
    _seenSettings = k;
    if (!settings.dimWhenIdle) {
      wake('setting');
    } else if (!awake) {
      // A new level while dimmed (only reachable from code; the owner's
      // touch wakes first).
      unawaited(screen.dim(settings.dimLevel));
      notifyListeners();
    } else {
      _restart();
    }
  }

  void _cancel() {
    _dimTimer?.cancel();
    _saverTimer?.cancel();
    _dimTimer = _saverTimer = null;
  }

  void _restart() {
    _cancel();
    if (!_running || !settings.dimWhenIdle || _moving) return;
    _dimTimer = Timer(delay, () => _enter(DimState.dim));
    _saverTimer = Timer(saverDelay, () => _enter(DimState.saver));
  }

  void _enter(DimState s) {
    if (_disposed || !_running || _moving || !settings.dimWhenIdle) return;
    if (_state == s) return;
    final wasAwake = awake;
    _state = s;
    if (wasAwake) unawaited(screen.dim(settings.dimLevel));
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    stop();
    _bus?.removeListener(_onBus);
    settings.removeListener(_settingsChanged);
    super.dispose();
  }
}
