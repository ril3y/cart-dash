import 'package:cart_dash/src/control/notice_center.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/time/system_time.dart';
import 'package:cart_dash/src/time/zone_sync.dart';
import 'package:cart_dash/src/weather/weather_model.dart';
import 'package:cart_dash/src/weather/weather_service.dart';
import 'package:flutter_test/flutter_test.dart';

final _t = DateTime.utc(2026, 11, 18, 23);

/// A weather service whose report and fix the test sets.
class _Weather extends WeatherService {
  _Weather() : super(autoPoll: false);
  WeatherReport? r;
  bool live = true;
  @override
  WeatherReport? get report => r;
  @override
  bool get fixLive => live;

  void answer(String? zone) {
    r = WeatherReport(
      source: WeatherSource.nws,
      fetchedAt: _t,
      at: const GeoPoint(24.56, -81.78),
      now: WeatherNow(
          at: _t, condition: WeatherCondition.clear, text: '', isDay: true),
      timeZone: zone,
    );
    notifyListeners();
  }
}

class _System implements SystemTime {
  _System(this.zone, {this.refuse = false});
  String? zone;
  final bool refuse;
  final sets = <String>[];
  @override
  Future<SystemTimeStatus> status() async => SystemTimeStatus(zone: zone);
  @override
  Future<SetZoneResult> setZone(String id) async {
    sets.add(id);
    if (refuse) return const SetZoneResult(ok: false, error: 'refused');
    zone = id;
    return SetZoneResult(ok: true, method: 'property', zone: id);
  }

  @override
  Future<bool> openDateSettings() async => true;
}

void main() {
  late DashSettings settings;
  late _Weather weather;
  late NoticeCenter notices;
  var gpsLive = true;

  setUp(() {
    settings = DashSettings.memory();
    weather = _Weather();
    notices = NoticeCenter.memory(clock: () => _t);
    gpsLive = true;
  });

  ZoneSync sync(SystemTime? system) => ZoneSync(
      settings: settings,
      weather: weather,
      liveFix: () => gpsLive,
      system: system,
      notices: notices);

  test('GPS zone: the dash follows it and the head unit is set once', () async {
    final sys = _System('Asia/Shanghai');
    final z = sync(sys);
    weather.answer('America/New_York');
    await pumpEventQueue();
    expect(settings.gpsTimeZone, 'America/New_York');
    expect(settings.effectiveTimeZone, 'America/New_York');
    expect(sys.sets, ['America/New_York']);
    expect(notices.notices.single.kind, 'time');
    expect(notices.notices.single.body, contains('restarts'));
    // The same zone again: nothing more is written or posted.
    weather.answer('America/New_York');
    await pumpEventQueue();
    expect(sys.sets, hasLength(1));
    expect(notices.notices, hasLength(1));
    z.dispose();
  });

  test('the head unit already right: nothing written, no notice', () async {
    final sys = _System('America/New_York');
    final z = sync(sys);
    weather.answer('America/New_York');
    await pumpEventQueue();
    expect(sys.sets, isEmpty);
    expect(notices.notices, isEmpty);
    z.dispose();
  });

  test('a simulated or saved position never changes the zone', () async {
    final sys = _System('Asia/Shanghai');
    final z = sync(sys);
    gpsLive = false;
    weather.answer('America/Chicago');
    weather.live = false;
    gpsLive = true;
    weather.answer('America/Chicago');
    await pumpEventQueue();
    expect(settings.gpsTimeZone, isNull);
    expect(sys.sets, isEmpty);
    z.dispose();
  });

  test('a zone picked by hand wins; the head unit is left alone', () async {
    final sys = _System('Asia/Shanghai');
    settings.pickTimeZone('America/Denver');
    final z = sync(sys);
    weather.answer('America/New_York');
    await pumpEventQueue();
    expect(settings.gpsTimeZone, 'America/New_York', reason: 'still kept');
    expect(settings.effectiveTimeZone, 'America/Denver');
    expect(sys.sets, isEmpty);
    // Back to automatic: GPS's zone, and now the head unit too.
    settings.autoTimeZone = true;
    await pumpEventQueue();
    expect(settings.effectiveTimeZone, 'America/New_York');
    expect(sys.sets, ['America/New_York']);
    z.dispose();
  });

  test('refused by the system: no notice, the dash still follows GPS',
      () async {
    final sys = _System('Asia/Shanghai', refuse: true);
    final z = sync(sys);
    weather.answer('America/New_York');
    await pumpEventQueue();
    expect(sys.sets, ['America/New_York']);
    expect(notices.notices, isEmpty);
    expect(settings.effectiveTimeZone, 'America/New_York');
    z.dispose();
  });

  test('off Android (no system clock): the dash still follows GPS', () async {
    final z = sync(null);
    weather.answer('America/New_York');
    await pumpEventQueue();
    expect(settings.effectiveTimeZone, 'America/New_York');
    z.dispose();
  });
}
