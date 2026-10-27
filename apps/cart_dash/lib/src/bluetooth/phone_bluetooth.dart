import 'package:flutter/foundation.dart';

/// How a phone pairs with the head unit's phone Bluetooth.
enum PhonePairing {
  /// A fixed PIN ([PhoneBtState.pin]) for a phone that asks for one; a
  /// phone that shows a code instead just confirms it (the unit accepts
  /// on its side).
  pin,

  /// The phone and the unit show the same code; confirm it on both (the
  /// system pairing dialog on this device).
  confirmCode,
}

/// The head unit's phone Bluetooth as Settings › Bluetooth and the Add
/// phone guide show it. Every field is null until read.
@immutable
class PhoneBtState {
  const PhoneBtState({
    this.enabled,
    this.unitName,
    this.pin,
    this.connected = false,
    this.phoneName,
    this.phoneAddress,
    this.autoConnect,
    this.pairingCode,
    this.pairingPhone,
  });

  /// The phone radio is on.
  final bool? enabled;

  /// The name phones see when they look for the unit ("CAR1786").
  final String? unitName;

  /// The PIN a phone asking for one enters; null = none known.
  final String? pin;

  /// A phone is connected now.
  final bool connected;

  /// The connected phone's name, when the unit tells it.
  final String? phoneName;
  final String? phoneAddress;

  /// The unit reconnects the last phone by itself.
  final bool? autoConnect;

  /// The code of a pairing in progress ("123456"), when the unit tells
  /// it; cleared once the phone connects.
  final String? pairingCode;

  /// The phone that is pairing, when the unit tells it.
  final String? pairingPhone;

  /// What to call the connected phone.
  String get phoneLabel => phoneName ?? pairingPhone ?? phoneAddress ?? 'Phone';

  PhoneBtState copyWith({
    bool? enabled,
    String? unitName,
    String? pin,
    bool? connected,
    String? phoneName,
    String? phoneAddress,
    bool? autoConnect,
    String? Function()? pairingCode,
    String? Function()? pairingPhone,
  }) =>
      PhoneBtState(
        enabled: enabled ?? this.enabled,
        unitName: unitName ?? this.unitName,
        pin: pin ?? this.pin,
        connected: connected ?? this.connected,
        phoneName: phoneName ?? this.phoneName,
        phoneAddress: phoneAddress ?? this.phoneAddress,
        autoConnect: autoConnect ?? this.autoConnect,
        pairingCode: pairingCode == null ? this.pairingCode : pairingCode(),
        pairingPhone: pairingPhone == null ? this.pairingPhone : pairingPhone(),
      );

  @override
  bool operator ==(Object other) =>
      other is PhoneBtState &&
      other.enabled == enabled &&
      other.unitName == unitName &&
      other.pin == pin &&
      other.connected == connected &&
      other.phoneName == phoneName &&
      other.phoneAddress == phoneAddress &&
      other.autoConnect == autoConnect &&
      other.pairingCode == pairingCode &&
      other.pairingPhone == pairingPhone;

  @override
  int get hashCode => Object.hash(enabled, unitName, pin, connected, phoneName,
      phoneAddress, autoConnect, pairingCode, pairingPhone);
}

/// The phone's Bluetooth on this head unit, read for Cart Dash's own
/// Settings › Bluetooth and Add phone pages (HeadUnit.phoneBluetooth()).
/// Read-only for now: renaming, the PIN, connect, disconnect and forget
/// stay in the unit's own app until a safe way in is verified.
abstract class PhoneBluetooth {
  ValueListenable<PhoneBtState> get state;

  PhonePairing get pairing;

  /// This device can ask the system to make it visible to phones
  /// ([requestVisible]).
  bool get canRequestVisible => false;

  /// Asks the system to make the device visible to phones for a while (its
  /// own dialog). Does nothing where [canRequestVisible] is false.
  Future<void> requestVisible() async {}

  /// While a pairing page is open: follow the pairing itself (the code
  /// and the phone's name) where that costs something to watch. Counted;
  /// each [watchPairing] needs one [unwatchPairing].
  void watchPairing() {}
  void unwatchPairing() {}

  void dispose();
}

/// Simulated phone Bluetooth (the Mac, and tests): a unit called
/// "CART DASH" with PIN 0000 and a phone connected.
class SimPhoneBluetooth extends PhoneBluetooth {
  SimPhoneBluetooth(
      {PhoneBtState initial = const PhoneBtState(
          enabled: true,
          unitName: 'CART DASH',
          pin: '0000',
          connected: true,
          phoneName: 'Sim iPhone',
          phoneAddress: '00:11:22:33:44:55',
          autoConnect: true),
      this.pairing = PhonePairing.pin})
      : _state = ValueNotifier(initial);

  final ValueNotifier<PhoneBtState> _state;

  @override
  final PhonePairing pairing;

  /// How many pages are following a pairing.
  int watchers = 0;

  @override
  ValueListenable<PhoneBtState> get state => _state;

  /// Test hook: what the unit reports next.
  PhoneBtState get value => _state.value;
  set value(PhoneBtState s) => _state.value = s;

  @override
  void watchPairing() => watchers++;

  @override
  void unwatchPairing() => watchers--;

  @override
  void dispose() => _state.dispose();
}
