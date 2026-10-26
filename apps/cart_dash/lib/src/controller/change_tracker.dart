import 'dart:math' as math;

import 'package:cart_core/cart_core.dart';

/// One reading that changed: its value now, the value it held before the
/// change, and when the change was seen (the snapshot's `readAt`).
class ReadingChange {
  const ReadingChange({
    required this.current,
    required this.previous,
    required this.changedAt,
    ControllerValue? latest,
    this.min,
    this.max,
    this.changedLastPoll = false,
  }) : latest = latest ?? current;

  /// The reading as of the snapshot that recorded the change.
  final ControllerValue current;

  /// The reading immediately before that change (the `old` of `old → new`).
  final ControllerValue previous;

  /// Timestamp of the snapshot that recorded the change.
  final DateTime changedAt;

  /// The reading in the newest snapshot (ticks with sub-threshold jitter,
  /// unlike [current], which is frozen at the last counted change).
  final ControllerValue latest;

  /// Smallest / largest numeric value seen since the tracker was reset
  /// (null for enum / digital readings).
  final double? min, max;

  /// Moved past the threshold in the newest snapshot.
  final bool changedLastPoll;

  String get name => current.name;
}

/// Tracks the previous value of every controller reading across snapshots and
/// surfaces only the ones that changed recently, most-recently-changed first.
///
/// Feed it each [ControllerReadout] with [ingest]; ask for the active list
/// with [changesWithin].
///
/// Noise handling (the point of the view is to spot a real input moving, not
/// to watch currents and temperatures jitter):
///
///   * Numeric / analog readings (those with a scaled [ControllerValue.value],
///     e.g. voltages, currents, temperatures) only count as changed when they
///     move by more than an epsilon:
///         epsilon = [absEpsilon] + [relEpsilon] * max(|old|, |new|)
///     The absolute floor catches small-magnitude signals; the relative term
///     lets large-magnitude signals (a ~48 V pack, currents in the hundreds)
///     need a proportional move before they show. Defaults: 0.1 absolute and
///     2 % relative.
///   * Digital / enum / unscaled readings (those with no numeric `value`, e.g.
///     `BrakeDI`, `FwdDI`, gear/state enums) count *any* change: the raw
///     register value is compared, falling back to the display text. This is
///     exactly what the bring-up needs — pump the brake and watch the bit
///     flip, with no epsilon to swallow a 0↔1 move.
///
/// The first time a reading is seen it is only recorded as a baseline; it is
/// not reported as a change (so opening the view does not flash all ~188
/// rows). A reading's displayed value is frozen at the moment of its last
/// counted change, so the `old → new` pair stays crisp and sub-epsilon jitter
/// does not drift the shown value.
class ControllerChangeTracker {
  ControllerChangeTracker({
    this.absEpsilon = defaultAbsEpsilon,
    this.relEpsilon = defaultRelEpsilon,
  });

  /// Absolute floor of the analog change threshold.
  static const double defaultAbsEpsilon = 0.1;

  /// Relative part of the analog change threshold (fraction of magnitude).
  static const double defaultRelEpsilon = 0.02;

  final double absEpsilon;
  final double relEpsilon;

  final Map<String, ControllerValue> _current = {};
  final Map<String, ControllerValue> _previous = {};
  final Map<String, DateTime> _changedAt = {};
  final Map<String, ControllerValue> _latest = {};
  final Map<String, (double, double)> _range = {};
  Set<String> _lastPollChanged = const {};

  /// Drops all history (e.g. when the controller link changes).
  void reset() {
    _current.clear();
    _previous.clear();
    _changedAt.clear();
    _latest.clear();
    _range.clear();
    _lastPollChanged = const {};
  }

  /// Numeric value of [v] for the observed range: the scaled value, or the
  /// raw register when the reading is unscaled (text is just the number).
  static double? _numeric(ControllerValue v) {
    if (v.value != null) return v.value!.toDouble();
    final r = v.raw;
    if (r != null && v.text.trim() == '$r') return r.toDouble();
    return null;
  }

  /// Folds one snapshot in, recording a change for every reading that moved
  /// past the threshold since its last recorded value.
  void ingest(ControllerReadout readout) {
    final moved = <String>{};
    for (final v in readout.values) {
      _latest[v.name] = v;
      final n = _numeric(v);
      if (n != null) {
        final r = _range[v.name];
        _range[v.name] =
            r == null ? (n, n) : (math.min(r.$1, n), math.max(r.$2, n));
      }
      final cur = _current[v.name];
      if (cur == null) {
        _current[v.name] = v; // baseline: not a change
        continue;
      }
      if (_changed(cur, v)) {
        _previous[v.name] = cur;
        _current[v.name] = v;
        _changedAt[v.name] = readout.readAt;
        moved.add(v.name);
      }
      // Unchanged (within epsilon): keep the frozen value and timestamp.
    }
    _lastPollChanged = moved;
  }

  /// Readings that changed within [window] of [now], most recent first.
  List<ReadingChange> changesWithin(DateTime now, Duration window) {
    final out = <ReadingChange>[];
    for (final e in _changedAt.entries) {
      if (now.difference(e.value) <= window) {
        out.add(ReadingChange(
          current: _current[e.key]!,
          previous: _previous[e.key]!,
          changedAt: e.value,
          latest: _latest[e.key],
          min: _range[e.key]?.$1,
          max: _range[e.key]?.$2,
          changedLastPoll: _lastPollChanged.contains(e.key),
        ));
      }
    }
    out.sort((a, b) => b.changedAt.compareTo(a.changedAt));
    return out;
  }

  /// True when [b] differs from [a] by more than the threshold for its kind.
  bool _changed(ControllerValue a, ControllerValue b) {
    final av = a.value, bv = b.value;
    // Enum / digital / unscaled: no numeric value on one side. Any change in
    // the raw register counts; fall back to the display text.
    if (av == null || bv == null) {
      if (a.raw != null && b.raw != null) return a.raw != b.raw;
      return a.text != b.text;
    }
    final x = av.toDouble(), y = bv.toDouble();
    final eps = absEpsilon + relEpsilon * math.max(x.abs(), y.abs());
    return (x - y).abs() > eps;
  }
}
