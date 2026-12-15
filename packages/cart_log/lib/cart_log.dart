/// Cart Dash sessions and telemetry (pure Dart).
///
/// ```
/// vehicle bus ──► Recorder ──► LogStore ◄── SessionDetector (charge, trip)
///                                  │
///                                  ▼
///                          SessionAnalyzer ──► metrics
///                                  │
///                                  ▼
///                       ChartSpec ──► chart views (app / cart_ui)
/// ```
///
/// - [Recorder]: samples the bus (read-only) while a session wants it,
///   per-key [RecordHint]s from the bus registry, small transactions.
/// - [ChargeDetector]: charge sessions (open/close/grace/backdate/resume).
/// - [ChargeAnalyzer]: Ah, Wh, peak A, end V, stages … at close.
/// - [TripDetector]: trips, key on to key off, kept past 500 yd.
/// - [TripAnalyzer]: distance, energy, Wh/mi, sag, resistance … at close;
///   [TripCapabilities] says what a source set cannot show.
/// - [LogStore]: [MemoryLogStore] here; SQLite in `package:cart_log/sqlite.dart`.
/// - [ChartSpec]: declarative charts over a session's signals.
library;

export 'src/charge_summary.dart';
export 'src/chart_spec.dart';
export 'src/detector.dart';
export 'src/extras.dart';
export 'src/history.dart'
    show
        HistoryScope,
        RetiredHistoryBinding,
        StoredCharge,
        HistoryGap,
        HistoryDisposition,
        clockCorrectionFor;
export 'src/history_sync.dart';
export 'src/lease.dart';
export 'src/legacy.dart';
export 'src/model.dart';
export 'src/pack_epoch.dart' show PackEpoch, PackEpochReason;
export 'src/recorder.dart';
export 'src/setup_commit.dart';
export 'src/store.dart';
export 'src/trip_detector.dart';
export 'src/trip_summary.dart';
