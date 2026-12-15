import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/map/android_location.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
      'review 2026-12-14 (Codex probe) GPS keeps receiver time and elapsed age',
      () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const events = EventChannel('cartdash/location');
    late MockStreamHandlerEventSink sink;
    messenger.setMockStreamHandler(
        events, MockStreamHandler.inline(onListen: (_, s) => sink = s));
    addTearDown(() => messenger.setMockStreamHandler(events, null));
    final location = AndroidLocationSource();
    final bus = VehicleBus();
    final dashTime = DateTime.utc(2026, 12, 7);
    final gps = GpsBusSource(location, bus.claimWriter(), clock: () => dashTime)
      ..start();
    await pumpEventQueue();
    final next = location.fixes.first;
    final observed = DateTime.utc(2026, 12, 14);
    sink.success({
      'type': 'fix',
      'lat': 33.0,
      'lon': -84.0,
      'time': observed.millisecondsSinceEpoch,
      'ageMs': 4200,
    });
    final fix = (await next)!;
    expect(fix.at.isAtSameMomentAs(observed), isTrue);
    const age = Duration(milliseconds: 4200);
    expect(fix.ageAtReceipt, age);
    expect(bus.latest(Keys.gpsLat)!.timestamp, dashTime.subtract(age));
    expect(bus.latest(Keys.gpsFix)!.asBool, isTrue);
    await gps.stop();
    await bus.close();
  });
}
