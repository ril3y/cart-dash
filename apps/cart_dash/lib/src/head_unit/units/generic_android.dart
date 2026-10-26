import 'package:cart_core/cart_core.dart' show LocationSource, SerialConnector;
import 'package:flutter/services.dart';

import '../../controller/usb_serial_link.dart' show usbSerialConnector;
import '../../map/android_location.dart';
import '../head_unit.dart';

/// Any Android device Cart Dash does not recognise: standard Android only,
/// none of the QF firmware paths. Sources default to the simulator (no cart
/// is known to be wired), but the standard pieces are there: the GPS
/// receiver with one plain request, and the FTDI controller cable over USB
/// host if the owner picks the live controller in Settings › Data sources.
/// No media or Wi-Fi yet (a MediaSession source would go here).
class GenericAndroidHeadUnit extends HeadUnit {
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
  SerialConnector? controllerTransport() => usbSerialConnector;

  @override
  LocationSource Function()? locationSourceFactory() =>
      AndroidLocationSource.new;
}
