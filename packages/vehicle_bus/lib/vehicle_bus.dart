/// Cart Dash vehicle bus (pure Dart, imports no driver).
///
/// - [Signal]: key, value, unit, quality (live | stale | sim | replay),
///   timestamp, source.
/// - [Keys]: the key registry; publishing an unknown key throws.
/// - [Scope] / [ScopeSet]: read permissions and rate caps.
/// - [VehicleBus]: latest values + throttled subscriptions; one
///   [BusWriter] (held by `cart_core`).
/// - [ChargeHistorySource] / [PastCharge]: charges a device kept a record
///   of (its own history), device-neutral.
/// - [analyzeLimit] and friends: which limit is active, from controller
///   values and settings.
library;

export 'src/bus.dart';
export 'src/charge_history.dart';
export 'src/keys.dart';
export 'src/limit_reason.dart';
export 'src/scopes.dart';
export 'src/signal.dart';
