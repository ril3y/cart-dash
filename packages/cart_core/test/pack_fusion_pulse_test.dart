// The Lester's finish stage pulses its current off for 10–20 s while it
// still reports charging (cart_log.db on the K706, 2026-11-06 22:15:54 and
// 22:17:11: `battery.state` went `resting` the same second the current
// read 0 A, `charging` again the second it read 8 A). A pulse is not the
// end of the charge: the state holds.
import 'package:cart_core/cart_core.dart';
import 'package:test/test.dart';

final t0 = DateTime(2026, 11, 6, 22, 15);
DateTime at(num s) => t0.add(Duration(milliseconds: (s * 1000).round()));

void main() {
  late VehicleBus bus;
  late BusWriter w;
  late PackFusion f;

  void put(Map<String, Object?> v, num s, {String source = 'excar.live'}) {
    for (final e in v.entries) {
      w.put(e.key, e.value,
          quality: SignalQuality.live, source: source, at: at(s));
    }
  }

  setUp(() {
    bus = VehicleBus();
    w = bus.claimWriter();
    f = PackFusion(
        bus: bus,
        writer: w,
        adapters: [const ChargerPackAdapter(), ControllerPackAdapter()]);
  });

  String? state() => bus.latest(Keys.batteryState)?.value as String?;

  /// One second of the recorded pattern: the controller every 5 s at 0 A
  /// and 0 mph, the charger every 2–3 s at [amps]; the model at 4 Hz.
  void second(int s, double amps, {bool? charging = true}) {
    if (s % 5 == 0) put({Keys.packCurrent: 0.0, Keys.speedMph: 0.0}, s);
    if (s % 3 == 0 || s % 5 == 2) {
      put({
        Keys.chargerAmps: amps,
        Keys.chargerVolts: 59.3,
        Keys.chargerCharging: charging,
        Keys.chargerAcPresent: true,
        Keys.chargerStage: 'finish',
      }, s, source: 'charger.live');
    }
    for (var q = 0; q < 4; q++) {
      f.update(at(s + q / 4));
    }
  }

  test('a 10 s off-pulse while the charger still says charging holds', () {
    for (var s = 0; s < 60; s++) {
      second(s, 8.0);
    }
    expect(state(), PackStates.charging);
    for (var s = 60; s < 71; s++) {
      second(s, 0.0);
      expect(state(), PackStates.charging, reason: 'at $s s');
    }
    for (var s = 71; s < 80; s++) {
      second(s, 8.0);
    }
    expect(state(), PackStates.charging);
  });
}
