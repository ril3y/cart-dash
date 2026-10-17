import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:excar_driver/excar_driver.dart';
import 'package:excar_driver/io.dart';
import 'package:excar_protocol/excar_protocol.dart';
import 'package:excar_tables/excar_tables.dart';
import 'package:excar_tables/io.dart';

/// Real 2026-10-17 captures (shared with excar_protocol's vectors).
List<CaptureLine> capture(String name) =>
    parseHexCapture(File('../excar_protocol/test/vectors/2026-10-17-$name.hex')
        .readAsStringSync());

Map<String, dynamic> pythonExpected() =>
    jsonDecode(File('test/fixtures/python-expected.json').readAsStringSync())
        as Map<String, dynamic>;

Map<String, dynamic> pythonFullDump() =>
    jsonDecode(File('../excar_tables/test/fixtures/p0301-full-dump.json')
        .readAsStringSync()) as Map<String, dynamic>;

Future<ExcarTableStore> tableStore() => packageTableStore();

Future<String> seedJson() => readDriverAsset(kDefaultSimSeed);

/// Fast timeouts for in-memory links.
const fastConfig =
    ExcarControllerConfig(responseTimeout: Duration(milliseconds: 5));
const probingConfig = ExcarControllerConfig(
    responseTimeout: Duration(milliseconds: 5), knownReadModes: {});

/// Wraps a link: can go silent, or tamper with the next matching reply.
class TamperLink implements SerialLink {
  TamperLink(this.inner);
  final SerialLink inner;
  bool mute = false;

  /// Applied once to the next reply whose request matches.
  bool Function(Uint8List request)? matchNext;
  Uint8List Function(Uint8List reply)? tamper;
  Uint8List? _lastReq;

  @override
  Future<void> write(Uint8List data) async {
    _lastReq = data;
    if (!mute) await inner.write(data);
  }

  @override
  Future<Uint8List> read(
      {required Duration timeout, int maxBytes = 512}) async {
    if (mute) {
      await Future<void>.delayed(timeout);
      return Uint8List(0);
    }
    final r = await inner.read(timeout: timeout, maxBytes: maxBytes);
    final m = matchNext;
    if (r.isNotEmpty && m != null && _lastReq != null && m(_lastReq!)) {
      matchNext = null;
      return tamper!(r);
    }
    return r;
  }

  @override
  Future<void> flush() => inner.flush();
  @override
  Future<void> close() => inner.close();
}
