// Runs CartCore on the simulators and prints the dash-relevant signals once a
// second. No hardware: sim sources only.
//
//   dart run tool/watch_bus.dart [drive|charging] [seconds]
import 'dart:async';

import 'package:cart_core/cart_core.dart';
import 'package:cart_core/io.dart';

Future<void> main(List<String> args) async {
  final scenario = SimScenario.parse(args.isEmpty ? 'drive' : args[0]);
  final seconds = args.length > 1 ? int.parse(args[1]) : 60;
  final core = CartCore.create(
      config: SourceConfig(scenario: scenario),
      assets: await loadPackageAssets(),
      simChargeLength: const Duration(seconds: 60));
  core.start();
  final bus = core.bus;
  String f(String key, [int digits = 1]) {
    final s = bus.latest(key);
    if (s == null) return '-';
    final v = s.value;
    final text = v is double ? v.toStringAsFixed(digits) : '$v';
    return s.isStale ? '($text)' : text;
  }

  for (var i = 1; i <= seconds; i++) {
    await Future<void>.delayed(const Duration(seconds: 1));
    print('${i.toString().padLeft(3)}s '
        'ctrl=${f(Keys.ctrlLink)} ${f(Keys.speedMph)} mph ${f(Keys.gear)} '
        '${f(Keys.packVoltage, 2)} V ${f(Keys.powerKw, 2)} kW '
        'limit=${f(Keys.ctrlLimitReason)} alarms=${f(Keys.alarmNames)} | '
        'charger=${f(Keys.chargerLink)} ${f(Keys.chargerStage)} '
        '${f(Keys.chargerSocPct, 0)} % ${f(Keys.chargerVolts)} V '
        '${f(Keys.chargerAmps)} A');
  }
  await core.stop();
}
