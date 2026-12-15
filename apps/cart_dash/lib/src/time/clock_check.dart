import 'dart:async';

import 'package:flutter/foundation.dart';

import 'system_time.dart';

/// How far the system clock can be trusted, judged against the unit's
/// hardware clock (docs: .claude/reviews/2026-12-14-clock-design.md, the
/// detection-only version the owner chose: no clock is ever set).
enum ClockQuality {
  /// No hardware clock to compare with (not this unit, or unreadable):
  /// the system clock is used as is.
  unknown,

  /// The system clock agrees with the hardware clock.
  ok,

  /// The system clock is off by [ClockCheck.noticeAfter] or more; the
  /// hardware clock is believed instead, for what needs the real time
  /// (weather, tides).
  off,
}

/// Compares the system clock with the hardware clock (on start, on resume
/// and every [every]) and gives the real time to what needs it.
///
/// The K706's system clock stops while the cart is off; its hardware clock
/// keeps time (and Android's network time fixes the system clock only with
/// internet). So after a night off, "now" can be a day behind.
///
/// [now] is the system clock while it agrees with the hardware clock. While
/// the two disagree by [noticeAfter] or more (until they agree within
/// [clearBelow] again) it is the last hardware-clock reading carried on by
/// a monotonic stopwatch: never the adjustable system clock, so Android
/// setting its clock meanwhile cannot apply the correction twice. The
/// stopwatch does not run while the unit sleeps, so [every] is short and
/// a resume checks at once. A failed or partial read keeps the last good
/// state; [verified] says whether that state is recent (a good reading
/// within [trustFor], and none missed since a resume). Only weather and
/// tides use it; logs keep raw system time.
class ClockCheck extends ChangeNotifier {
  ClockCheck(this._system,
      {DateTime Function()? systemNow,
      Duration Function()? monotonic,
      this.every = const Duration(seconds: 15),
      this.readTimeout = const Duration(seconds: 2),
      this.trustFor = const Duration(minutes: 2),
      this.noticeAfter = const Duration(minutes: 10),
      this.clearBelow = const Duration(minutes: 2),
      DateTime? floor})
      : _systemNow = systemNow ?? DateTime.now,
        _monotonic = monotonic ?? _stopwatch(),
        floor = floor ?? DateTime.utc(2026, 12);

  static Duration Function() _stopwatch() {
    final s = Stopwatch()..start();
    return () => s.elapsed;
  }

  final SystemTime? _system;
  final DateTime Function() _systemNow;
  final Duration Function() _monotonic;

  /// The hardware clock at the last good reading, and the monotonic time
  /// it was taken at.
  DateTime? _anchor;
  Duration _anchorMono = Duration.zero;
  final Duration every;
  final Duration noticeAfter, clearBelow;

  /// A read that takes longer is abandoned (its late answer ignored) so
  /// the next check can run.
  final Duration readTimeout;

  /// How long a good reading is trusted without another.
  final Duration trustFor;

  /// Monotonic time of the last good reading (null: none yet).
  Duration? _goodMono;
  bool _resumedSinceGood = false;
  Duration _resumeMono = Duration.zero;
  bool _wasVerified = false, _wasLost = false;

  /// Bumped on resume: a read started before it cannot verify after it.
  int _gen = 0;

  /// A hardware clock before this (a lost battery: 1970, 2000) is not
  /// believed.
  final DateTime floor;

  ClockQuality _quality = ClockQuality.unknown;
  Duration _skew = Duration.zero;
  Timer? _timer;
  Future<void>? _running;
  bool _disposed = false;

  ClockQuality get quality => _quality;

  /// System minus hardware clock at the last check (negative: the system
  /// clock is behind). Zero unless [quality] is [ClockQuality.off].
  Duration get skew => _skew;

  /// The real time as best known: the system clock when it is right, else
  /// the hardware clock carried on monotonically.
  DateTime now() {
    final a = _anchor;
    if (_quality != ClockQuality.off || a == null) return _systemNow();
    return a.add(_monotonic() - _anchorMono).toLocal();
  }

  /// A good reading within [trustFor], and none missed since a resume.
  bool get verified {
    final g = _goodMono;
    return g != null && !_resumedSinceGood && _monotonic() - g <= trustFor;
  }

  /// The system clock (what the bus and the logs stamp) is right within
  /// [confirmSkew], by a verified reading: records made now have
  /// comparable times. Stricter than [quality] ok, which tolerates more
  /// skew before it tells the owner.
  ///
  /// Compared live (the system clock now against [verifiedNow]), so a
  /// system clock set just after a good reading is caught at once.
  bool get confirmed {
    final real = verifiedNow();
    return real != null && _systemNow().difference(real).abs() <= confirmSkew;
  }

  /// Real time from the hardware clock carried on monotonically, while
  /// [verified]; null otherwise. Independent of the system clock (which may
  /// be off by minutes and still "ok", or set at any moment): what device
  /// clock checks are taken against.
  DateTime? verifiedNow() {
    final a = _anchor;
    if (a == null || !verified) return null;
    return a.add(_monotonic() - _anchorMono);
  }

  /// The most skew [confirmed] allows (well inside history matching's
  /// 2-minute tolerance).
  static const confirmSkew = Duration(seconds: 30);

  /// This unit has a hardware clock (it gave a good reading once), and it
  /// has gone unverified: no good reading within [trustFor], or none
  /// [readTimeout] after a resume. Units without one never report this.
  bool get lost {
    if (_goodMono == null || verified) return false;
    if (_resumedSinceGood && _goodMono! <= _resumeMono) {
      return _monotonic() - _resumeMono >= readTimeout;
    }
    return true;
  }

  /// Checks before the first use (bounded by [readTimeout]: a unit that
  /// does not answer leaves the system clock in use).
  Future<void> first() => check();

  /// Back from sleep: the stopwatch stood still meanwhile, so the state is
  /// unverified until a good reading; checks at once.
  Future<void> resumed() {
    _resumedSinceGood = true;
    _resumeMono = _monotonic();
    _gen++; // a read already under way answers for before the sleep
    _refreshVerified();
    return _running = _start();
  }

  /// Checks now and then every [every] (and on [check] calls, e.g. on
  /// resume).
  void start() {
    if (_system == null || _timer != null) return;
    unawaited(check());
    _timer = Timer.periodic(every, (_) => unawaited(check()));
  }

  /// One comparison; overlapping calls share one read.
  Future<void> check() => _running ??= _start();

  Future<void> _start() {
    final f = _check(); // never throws: read errors are caught inside
    unawaited(f.whenComplete(() {
      if (identical(_running, f)) _running = null;
    }));
    return f;
  }

  Future<void> _check() async {
    final gen = _gen;
    SystemTimeStatus? s;
    try {
      s = await _system?.status().timeout(readTimeout);
    } on Object {
      s = null; // no answer in time, or the channel failed
    }
    if (_disposed || gen != _gen) return;
    if (s != null) apply(s);
    _refreshVerified();
  }

  void _refreshVerified() {
    final v = verified, l = lost;
    if (v == _wasVerified && l == _wasLost) return;
    _wasVerified = v;
    _wasLost = l;
    if (!_disposed) notifyListeners();
  }

  /// Applies one reading (tests feed these directly).
  @visibleForTesting
  void apply(SystemTimeStatus s) {
    final sys = s.utc, rtc = s.rtc;
    // A failed or partial read (either clock missing): keep what is known;
    // [verified] lapses if it goes on.
    if (sys == null || rtc == null) return;
    final ClockQuality q;
    var skew = Duration.zero;
    if (rtc.isBefore(floor)) {
      // The hardware clock itself is wrong (a lost battery).
      q = ClockQuality.unknown;
      _anchor = null;
      _goodMono = null;
    } else {
      final d = sys.difference(rtc);
      final far = d.abs() >= noticeAfter;
      final near = d.abs() < clearBelow;
      // Hysteresis: off until within clearBelow, ok until noticeAfter.
      final wasOff = _quality == ClockQuality.off;
      q = far || (wasOff && !near) ? ClockQuality.off : ClockQuality.ok;
      if (q == ClockQuality.off) skew = d;
      _anchor = rtc;
      _anchorMono = _goodMono = _monotonic();
      _resumedSinceGood = false;
    }
    final v = verified, l = lost;
    if (q == _quality && skew == _skew && v == _wasVerified && l == _wasLost) {
      return;
    }
    _wasVerified = v;
    _wasLost = l;
    _quality = q;
    _skew = skew;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}

/// "7 d 14 h", "3 h 5 min", "12 min": how far off the clock is.
String skewText(Duration d) {
  final a = d.abs();
  if (a.inDays >= 1) return '${a.inDays} d ${a.inHours % 24} h';
  if (a.inHours >= 1) return '${a.inHours} h ${a.inMinutes % 60} min';
  return '${a.inMinutes} min';
}
