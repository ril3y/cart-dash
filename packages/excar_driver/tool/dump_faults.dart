// Dumps the fault/alarm history records with their raw bytes and analog
// snapshot, plus lifetime counters. READMEM only, through the TCP bridge.
//
//   dart run tool/dump_faults.dart [host] [port]
import 'package:excar_driver/excar_driver.dart';
import 'package:excar_driver/io.dart';
import 'package:excar_tables/io.dart';

Future<void> main(List<String> args) async {
  final link = await TcpSerialLink.connect(
      args.isEmpty ? '127.0.0.1' : args[0],
      port: args.length > 1 ? int.parse(args[1]) : 5331);
  final c = ExcarController(link, await packageTableStore());
  final info = await c.connect();
  print('connected: $info');
  final f = await c.readFaults();
  for (final s in [f.faults, f.alarms]) {
    print('=== ${s.alarms ? 'ALARMS' : 'FAULTS'} swId=${s.swId} '
        'active=${s.active} last=${s.history.lastIndex}');
    for (final r in s.history.chronological) {
      final a = r.analog;
      print('slot ${r.slot} code ${r.rawCode.toRadixString(16)} '
          '${s.defFor(r)?.name} sub=${r.subcode} t=${r.timeHms} '
          'state=${r.mcState}\n'
          '   rpm=${a.motorRpm} Imot=${a.motorCurrentA} Iu=${a.motorUCurrentA} '
          'Iw=${a.motorWCurrentA} Idc=${a.dcCurrentA} Vdc=${a.dcVoltageV} '
          'Tm=${a.motorTempC} Tigbt=${a.igbtTempC}\n'
          '   raw=${r.raw.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ')}');
    }
    print('counters total=${s.counters.total}');
    for (final (i, n, d) in s.nonZeroCounters) {
      print('   [$i] ${d?.name} x$n');
    }
  }
  await link.close();
}
