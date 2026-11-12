import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:location_source/location_source.dart';
import 'package:test/test.dart';

void main() {
  group('geo', () {
    test('distance and bearing agree with offsetM', () {
      final (lat, lon) = offsetM(kSimCentreLat, kSimCentreLon, 100, 0);
      expect(
          distanceM(kSimCentreLat, kSimCentreLon, lat, lon), closeTo(100, 0.5));
      expect(
          bearingDeg(kSimCentreLat, kSimCentreLon, lat, lon), closeTo(90, 0.5));
      final (n, m) = offsetM(kSimCentreLat, kSimCentreLon, 0, -50);
      expect(bearingDeg(kSimCentreLat, kSimCentreLon, n, m), closeTo(180, 0.5));
    });
  });

  group('SimLocationSource', () {
    test('the demo loop is a closed route of about a kilometre', () {
      final s = SimLocationSource();
      expect(s.loopLengthM, inInclusiveRange(900, 1400));
    });

    test('drives the loop at the given speed and comes back round', () {
      var mph = 10.0;
      final s = SimLocationSource(speedMph: () => mph);
      final fixes = <LocationFix?>[];
      s.fixes.listen(fixes.add);
      s.tick(Duration.zero);
      final start = fixes.last!;
      expect(start.lat, closeTo(kSimCentreLat, 1e-9));
      expect(start.speedMps, closeTo(10 * kMpsPerMph, 1e-9));

      // One second at 10 mph is ~4.47 m along the first segment.
      s.tick(const Duration(seconds: 1));
      expect(distanceM(start.lat, start.lon, fixes.last!.lat, fixes.last!.lon),
          closeTo(4.47, 0.05));

      // A whole lap later we are back where we started.
      final lapSeconds = s.loopLengthM / (10 * kMpsPerMph);
      s.tick(Duration(microseconds: ((lapSeconds - 1) * 1e6).round()));
      expect(distanceM(start.lat, start.lon, fixes.last!.lat, fixes.last!.lon),
          lessThan(0.5));

      // Reverse (negative speed) still moves forward along the loop.
      mph = -5;
      s.tick(const Duration(seconds: 2));
      expect(fixes.last!.speedMps, closeTo(5 * kMpsPerMph, 1e-9));
      expect(distanceM(start.lat, start.lon, fixes.last!.lat, fixes.last!.lon),
          closeTo(4.47, 0.05));
    });

    test('heading follows each segment of the loop', () {
      final s = SimLocationSource(speedMph: () => 20);
      final headings = <double>{};
      s.fixes.listen((f) => headings.add(f!.headingDeg!.roundToDouble()));
      // First segment: (0,0) -> (-40,40) metres = north-west.
      s.tick(Duration.zero);
      expect(headings.single, closeTo(315, 1));
      for (var i = 0; i < 150; i++) {
        s.tick(const Duration(seconds: 1));
      }
      // Clockwise loop: heads round through every quadrant.
      expect(headings.any((h) => h > 0 && h < 90), isTrue);
      expect(headings.any((h) => h > 90 && h < 180), isTrue);
      expect(headings.any((h) => h > 180 && h < 270), isTrue);
    });

    test('stands still at zero speed', () {
      final s = SimLocationSource(speedMph: () => 0);
      final fixes = <LocationFix?>[];
      s.fixes.listen(fixes.add);
      s.tick(Duration.zero);
      s.tick(const Duration(seconds: 5));
      expect(fixes, hasLength(2));
      expect(fixes[1]!.lat, fixes[0]!.lat);
      expect(fixes[1]!.lon, fixes[0]!.lon);
    });

    test('dropping the fix emits null and no positions until it is back', () {
      final s = SimLocationSource();
      final fixes = <LocationFix?>[];
      s.fixes.listen(fixes.add);
      s.tick(Duration.zero);
      s.hasFix = false;
      expect(fixes.last, isNull);
      expect(s.current, isNull);
      s.tick(const Duration(seconds: 1));
      expect(fixes, hasLength(2));
      s.hasFix = true;
      expect(fixes.last, isNotNull);
    });

    test('start ticks every interval; stop ends the stream', () {
      fakeAsync((async) {
        final s = SimLocationSource(interval: const Duration(seconds: 1));
        var n = 0, done = false;
        s.fixes.listen((_) => n++, onDone: () => done = true);
        s.start();
        expect(n, 1);
        async.elapse(const Duration(seconds: 3));
        expect(n, 4);
        unawaited(s.stop());
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 3));
        expect(n, 4);
        expect(done, isTrue);
      });
    });
  });
}
