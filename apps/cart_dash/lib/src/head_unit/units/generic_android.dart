import 'package:cart_core/cart_core.dart' show LocationSource, SerialConnector;
import 'package:cart_setup/cart_setup.dart';
import 'package:flutter/services.dart';

import '../../bluetooth/android_phone_bluetooth.dart';
import '../../bluetooth/phone_bluetooth.dart';
import '../../controller/usb_serial_link.dart' show usbSerialConnectorFor;
import '../../map/android_location.dart';
import '../head_unit.dart';
import 'android_system.dart';

/// Any Android device Cart Dash does not recognise: standard Android only,
/// none of the QF firmware paths. Sources default to the simulator (no cart
/// is known to be wired), but the standard pieces are there: the GPS
/// receiver with one plain request, and the FTDI controller cable over USB
/// host if the owner picks the live controller in Settings › Data sources.
/// No media or Wi-Fi yet (a MediaSession source would go here), and no
/// sound settings: an audiofx EQ on session 0 would shape only what Android
/// plays and is refused by some ROMs; left for when a non-QF unit needs it
/// (docs/specs/head-unit-audio-eq.md, section 4).
class GenericAndroidHeadUnit extends HeadUnit with AndroidSystem {
  const GenericAndroidHeadUnit(super.identity);

  @override
  String get id => 'generic-android';

  @override
  String get displayName {
    final model = identity.model;
    return model == null ? 'Android device' : 'Android device ($model)';
  }

  @override
  Future<void> takeScreen() =>
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);

  @override
  SerialConnector? controllerTransport(
          [CableChoice match = const AutoCable(),
          void Function(String?)? onSelectionIssue]) =>
      usbSerialConnectorFor(match, onSelectionIssue: onSelectionIssue);

  @override
  LocationSource Function()? locationSourceFactory() =>
      AndroidLocationSource.new;

  /// Android's own Bluetooth: its name, and the system's pairing dialog.
  @override
  PhoneBluetooth? phoneBluetooth() => AndroidPhoneBluetooth();
}
