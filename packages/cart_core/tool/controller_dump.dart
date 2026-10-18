// Prints what the Controller app shows for Settings or Live, through the
// app's own read path (readReadout: display conditions, unused-memory
// filter, scale fixes), with raw values. TCP bridge, READMEM only.
//
//   dart run tool/controller_dump.dart [live|settings] > dump.tsv
import 'package:cart_core/cart_core.dart';
import 'package:cart_core/src/controller_views.dart';
import 'package:cart_core/src/excar_source.dart';
import 'package:excar_driver/io.dart';
import 'package:excar_tables/io.dart';

Future<void> main(List<String> args) async {
  final kind = args.isNotEmpty && args[0] == 'settings'
      ? ReadoutKind.settings
      : ReadoutKind.live;
  final link = await TcpSerialLink.connect('127.0.0.1', port: 5331);
  final src = ExcarBusSource(
      link: link,
      tables: await packageTableStore(),
      writer: VehicleBus().claimWriter(),
      mode: SourceMode.bridge);
  if (!await src.connect()) throw StateError('no controller');
  final r = await readReadout(src, kind, DateTime.now());
  print('group\tname\tlabel\traw\ttext\tunit');
  for (final v in r.values) {
    print([v.group, v.name, v.label, v.raw, v.text, v.unit ?? ''].join('\t'));
  }
  await link.close();
}
