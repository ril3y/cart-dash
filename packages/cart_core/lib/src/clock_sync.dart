/// When the head unit may set the charger clock (spec 4.1 judge fix:
/// behind a setting, default at most once per day instead of every connect).
enum ClockSyncPolicy {
  never,
  oncePerDay,
  everyConnect;

  /// Whether a sync is due on a connect at [now], given the last successful
  /// sync (null = never synced).
  bool due(DateTime? lastSync, DateTime now) => switch (this) {
        never => false,
        everyConnect => true,
        oncePerDay => lastSync == null ||
            now.difference(lastSync) >= const Duration(days: 1),
      };
}
