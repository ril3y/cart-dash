// Charger-stage wording and which controller alarms are expected (listed
// in Faults without raising the status-bar alert), as plain functions.
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/bus_model.dart';
import 'package:cart_dash/src/charge_stage.dart';
import 'package:cart_dash/src/faults/expected_alarms.dart';
import 'package:flutter_test/flutter_test.dart';

const _ovCut = FaultInfo(code: 31, name: 'Over Voltage Cutback', isAlarm: true);
const _ovCutSpaced =
    FaultInfo(code: 77, name: 'over voltage  cutback 2', isAlarm: true);
const _uvCut =
    FaultInfo(code: 32, name: 'Under Voltage Cutback', isAlarm: true);
const _ovFault = FaultInfo(code: 40, name: 'Over Voltage', isFault: true);

final _catalog = FaultCatalog('TEST', {
  for (final f in [_ovCut, _ovCutSpaced, _uvCut, _ovFault]) f.code: f,
});

void main() {
  group('charge stage wording', () {
    test('only equalize and balance are post-charge', () {
      for (final s in ['equalize', 'balance']) {
        expect(isPostCharge(s), isTrue, reason: s);
      }
      for (final s in [null, '', 'bulk', 'absorption', 'float', 'Equalize']) {
        expect(isPostCharge(s), isFalse, reason: '$s');
        expect(postChargeLine(s), isNull, reason: '$s');
      }
      expect(postChargeLine('equalize'), 'Equalizing');
      expect(postChargeLine('balance'), 'Balancing');
    });

    test('countdown line: post-charge stage, topping off, full in, nothing',
        () {
      expect(chargeCountdownLine('equalize', 30), 'Equalizing');
      expect(chargeCountdownLine('bulk', 0), 'Topping off');
      expect(chargeCountdownLine('bulk', -2), 'Topping off');
      expect(chargeCountdownLine('bulk', 90), startsWith('Full in '));
      expect(chargeCountdownLine('bulk', null), isNull);
      expect(chargeCountdownLine(null, null), isNull);
    });

    test('no "Full in" at 100 % or in the finish stage', () {
      expect(chargeCountdownLine('absorb', 175, soc: 100), 'Topping off');
      expect(chargeCountdownLine('finish', 175, soc: 97), 'Topping off');
      expect(chargeCountdownLine('done', 175), 'Topping off');
      expect(chargeCountdownLine('absorb', 175, soc: 99.6), 'Topping off',
          reason: 'shows as 100 %');
      expect(chargeCountdownLine('balance', 175, soc: 100), 'Balancing');
      expect(
          chargeCountdownLine('absorb', 175, soc: 99), startsWith('Full in '));
    });

    test('stage word: capitalised, empty stays empty', () {
      expect(stageWord('bulk'), 'Bulk');
      expect(stageWord('Float'), 'Float');
      expect(stageWord(''), '');
    });

    test('the fourth step says Balance only when the charger reports it', () {
      expect(postChargeStep('balance'), 'Balance');
      expect(postChargeStep('equalize'), 'Equalize');
      expect(postChargeStep(null), 'Equalize');
      expect(postChargeStep('float'), 'Equalize');
    });
  });

  group('expected alarms', () {
    late VehicleBus vb;
    late BusWriter w;
    late BusModel bus;
    final t = DateTime(2026, 10, 26, 12);

    setUp(() {
      vb = VehicleBus();
      w = vb.claimWriter();
    });
    tearDown(() => bus.dispose());

    BusModel model(Map<String, Object?> values) {
      for (final e in values.entries) {
        w.put(e.key, e.value,
            quality: SignalQuality.live, source: 'test', at: t);
      }
      return bus = BusModel(vb);
    }

    test('over-voltage cutback while charging: expected, with a reason', () {
      model({
        Keys.chargerCharging: true,
        Keys.alarmCodes: [31, 32]
      });
      final why = alarmExpectedReason(_ovCut, bus);
      expect(why, contains('charging'));
      expect(unexpectedAlarms(bus, _catalog), [32]);
    });

    test('AC present without charging counts as charging', () {
      model({Keys.chargerAcPresent: true, Keys.speedMph: 8.0});
      expect(alarmExpectedReason(_ovCut, bus), contains('charging'));
    });

    test('parked, not charging: expected (regen only matters moving)', () {
      model({Keys.speedMph: 0.0});
      expect(alarmExpectedReason(_ovCut, bus), contains('stopped'));
      // Matched on the name, any spacing or case, any code.
      expect(alarmExpectedReason(_ovCutSpaced, bus), isNotNull);
    });

    test('moving and not charging: it alerts', () {
      model({
        Keys.speedMph: 12.0,
        Keys.alarmCodes: [31]
      });
      expect(bus.moving, isTrue);
      expect(alarmExpectedReason(_ovCut, bus), isNull);
      expect(unexpectedAlarms(bus, _catalog), [31]);
    });

    test('other alarms and faults, and unknown codes, always alert', () {
      model({
        Keys.chargerCharging: true,
        Keys.alarmCodes: [32, 40, 99]
      });
      expect(alarmExpectedReason(_uvCut, bus), isNull);
      expect(alarmExpectedReason(_ovFault, bus), isNull);
      expect(alarmExpectedReason(null, bus), isNull);
      expect(unexpectedAlarms(bus, _catalog), [32, 40, 99]);
      expect(unexpectedAlarms(bus, null), [32, 40, 99],
          reason: 'no catalog: nothing is expected');
    });

    test('no alarms: nothing unexpected', () {
      model({});
      expect(unexpectedAlarms(bus, _catalog), isEmpty);
    });
  });
}
