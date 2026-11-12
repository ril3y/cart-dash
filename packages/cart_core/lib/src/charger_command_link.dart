import 'confirmed_intent.dart';

/// What [ChargerCommandGate] needs from the live charger session: is the
/// link up, send one confirmed command, poll now. `ChargerBusSource`
/// implements it; nothing outside cart_core can reach it (this file is not
/// exported), so the gate stays the only way to a charger command.
abstract interface class ChargerCommandLink {
  /// The session is connected and identified (not released, not
  /// reconnecting).
  bool get ready;

  /// Sends [command] through the session's `ChargerClient` (behind the
  /// library's write allowlist). Throws when the link is down or the
  /// charger refuses or does not answer.
  Future<void> send(ChargerCommand command);

  /// Polls the charger now so the effect reaches the bus sooner.
  Future<void> poll();
}
