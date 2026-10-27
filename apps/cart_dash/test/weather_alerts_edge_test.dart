// Weather alert mapping and expiry edge cases the main weather tests do
// not reach: CAP corner cases, alerts with no end time, updates that
// reference several earlier messages, persistence of odd input.
import 'dart:convert';

import 'package:cart_dash/src/weather/weather_alerts.dart';
import 'package:flutter_test/flutter_test.dart';

import 'weather_helpers.dart';

WeatherAlert _noEnd(String event, String id) => WeatherAlert(
    id: id, event: event, headline: event, area: 'Monroe Lower Keys');

void main() {
  group('level mapping', () {
    test('an Emergency event is a warning; a Statement is minor', () {
      expect(wxAlert('Extreme Wind Emergency').level, AlertLevel.warning);
      expect(wxAlert('Special Weather Statement').level, AlertLevel.minor);
      expect(wxAlert('  TORNADO WARNING ').level, AlertLevel.warning,
          reason: 'trimmed, any case');
    });

    test('Exercise, Test and Draft messages are never shown', () {
      for (final status in ['Exercise', 'Test', 'Draft', 'System']) {
        final a = WeatherAlert(
            id: status,
            event: 'Tornado Warning',
            headline: '',
            area: '',
            status: status);
        expect(a.level, AlertLevel.none, reason: status);
        expect(a.activeAt(kWxNow), isFalse, reason: status);
      }
    });

    test('Extreme raises unless Unlikely; Past lowers anything to minor', () {
      expect(wxAlert('Flood Watch', severity: 'Extreme').level,
          AlertLevel.warning);
      expect(
          wxAlert('Flood Watch', severity: 'Extreme', certainty: 'Unlikely')
              .level,
          AlertLevel.advisory);
      expect(
          wxAlert('Tornado Warning', urgency: 'Past').level, AlertLevel.minor);
      expect(
          wxAlert('Heat Advisory',
                  severity: 'Severe',
                  urgency: 'Immediate',
                  certainty: 'Possible')
              .level,
          AlertLevel.advisory,
          reason: 'Severe+Immediate raises only when Observed or Likely');
    });

    test('asMarine keeps every field and caps a warning at advisory', () {
      final w =
          wxAlert('Tornado Warning', id: 'w', references: ['x'], vtec: 'NEW');
      final m = w.asMarine();
      expect(w.level, AlertLevel.warning);
      expect(m.level, AlertLevel.advisory);
      expect(m.marine, isTrue);
      expect(m.toJson()..remove('marine'), w.toJson()..remove('marine'));
    });
  });

  group('expiry and order', () {
    test('no end time at all: active (the service decides freshness)', () {
      expect(_noEnd('Flood Warning', 'f').activeAt(kWxNow), isTrue);
      expect(_noEnd('Flood Warning', 'f').until, isNull);
    });

    test('at the same level, an alert with an end comes before one without',
        () {
      final ended = wxAlert('Flood Warning',
          id: 'e', expires: kWxNow.add(const Duration(hours: 3)));
      final a = activeAlerts(
          [_noEnd('Flood Warning', 'n1'), ended, _noEnd('Flood Warning', 'n2')],
          kWxNow);
      expect(a.first.id, 'e');
      expect({a[1].id, a[2].id}, {'n1', 'n2'});
    });

    test('alerts without an end keep the order they came in', () {
      final input = [
        for (var i = 0; i < 5; i++) _noEnd('Flood Warning', 'n$i'),
      ];
      expect([for (final a in activeAlerts(input, kWxNow)) a.id],
          ['n0', 'n1', 'n2', 'n3', 'n4']);
    });

    test('below minor (cancelled) is never active', () {
      final c = wxAlert('Tornado Warning', messageType: 'Cancel');
      expect(activeAlerts([c], kWxNow), isEmpty);
    });
  });

  group('tracker', () {
    test('an update of two earlier messages inherits the higher level', () {
      final tr = AlertTracker();
      final warn = wxAlert('Tornado Warning', id: 'w1');
      final watch = wxAlert('Tornado Watch', id: 'a1');
      expect(tr.update([warn, watch], kWxNow), [warn]);
      tr.acknowledge('w1');
      // One message replacing both, still a warning: already seen.
      final merged =
          wxAlert('Tornado Warning', id: 'm1', references: ['a1', 'w1']);
      expect(tr.update([merged], kWxNow), isEmpty);
      expect(tr.isPending('m1'), isFalse);
    });

    test('an update downgraded below warning is not pending', () {
      final tr = AlertTracker()
        ..update([wxAlert('Tornado Warning', id: 'w1')], kWxNow);
      expect(tr.isPending('w1'), isTrue);
      final down =
          wxAlert('Severe Thunderstorm Watch', id: 'w2', references: ['w1']);
      expect(tr.update([down], kWxNow), isEmpty);
      expect(tr.isPending('w2'), isFalse);
      expect(tr.pendingIds, isEmpty);
    });

    test('acknowledgeAll clears every pending announcement', () {
      final tr = AlertTracker()
        ..update([
          wxAlert('Tornado Warning', id: 'a'),
          wxAlert('Flash Flood Warning', id: 'b'),
        ], kWxNow);
      expect(tr.pendingIds, unorderedEquals(['a', 'b']));
      tr.acknowledgeAll();
      expect(tr.pendingIds, isEmpty);
      // Still known: not announced again.
      expect(tr.update([wxAlert('Tornado Warning', id: 'a')], kWxNow), isEmpty);
    });

    test('loadJson keeps what it can read and ignores the rest', () {
      final tr = AlertTracker()
        ..loadJson({
          'known': {
            'good': {'level': 'warning', 'seen': kWxNow.toIso8601String()},
            'badLevel': {'level': 'loud', 'seen': kWxNow.toIso8601String()},
            'badDate': {'level': 'warning', 'seen': 'yesterday'},
            'notAMap': 3,
          },
          'pending': ['good', 7, null],
        });
      expect(tr.isPending('good'), isTrue);
      expect(tr.pendingIds, ['good']);
      expect(
          tr.update([wxAlert('Tornado Warning', id: 'good')], kWxNow), isEmpty);
      expect(tr.update([wxAlert('Tornado Warning', id: 'badLevel')], kWxNow),
          hasLength(1));
      // Not a map at all: nothing happens.
      AlertTracker().loadJson('nonsense');
      AlertTracker().loadJson(null);
    });
  });

  group('JSON', () {
    test('round trip keeps every field', () {
      final a = wxAlert('Tornado Warning',
          id: 'urn:x',
          references: ['urn:a', 'urn:b'],
          vtec: 'EXT',
          marine: true,
          ends: kWxNow.add(const Duration(hours: 2)));
      final back = WeatherAlert.fromJson(
          jsonDecode(jsonEncode(a.toJson())) as Map<String, dynamic>);
      expect(back.toJson(), a.toJson());
    });

    test('missing fields take the CAP defaults', () {
      final a = WeatherAlert.fromJson({'id': 'only-id'});
      expect(a.event, 'Weather alert');
      expect(a.status, 'Actual');
      expect(a.messageType, 'Alert');
      expect(a.severity, 'Unknown');
      expect(a.sender, 'National Weather Service');
      expect(a.references, isEmpty);
      expect(a.marine, isFalse);
      expect(a.expires, isNull);
      expect(a.activeAt(kWxNow), isTrue);
      final bad = WeatherAlert.fromJson({'id': 'x', 'expires': 'soon'});
      expect(bad.expires, isNull);
    });
  });

  group('status slot', () {
    test('minor weather never shows; alarms alone are amber', () {
      final s = statusAlerts(faults: 0, alarms: 0, weather: AlertLevel.minor);
      expect(s.isEmpty, isTrue);
      final a = statusAlerts(faults: 0, alarms: 2, weather: AlertLevel.none);
      expect(a.fault, FaultTone.alarm);
      expect(a.weather, isNull);
    });

    test('alert surface: nothing pending, nothing over the pane', () {
      expect(alertSurface(moving: false), AlertSurface.none);
      expect(alertSurface(moving: true, pending: AlertLevel.advisory),
          AlertSurface.none);
    });
  });
}
