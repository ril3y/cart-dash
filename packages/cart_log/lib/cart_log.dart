/// Cart Dash sessions and telemetry (pure Dart).
///
/// ```
/// vehicle bus ──► Recorder ──► LogStore ◄── SessionDetector (charge, …)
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
/// - [LogStore]: [MemoryLogStore] here; SQLite in `package:cart_log/sqlite.dart`.
/// - [ChartSpec]: declarative charts over a session's signals.
library;

export 'src/charge_summary.dart';
export 'src/chart_spec.dart';
export 'src/detector.dart';
export 'src/model.dart';
export 'src/recorder.dart';
export 'src/store.dart';
