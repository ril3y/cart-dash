import 'dart:convert';
import 'dart:io';

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/setup/setup_startup.dart';
import 'package:cart_log/cart_log.dart';
import 'package:cart_log/sqlite.dart';
import 'package:cart_setup/cart_setup.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('startup_checkpoint'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<CartStartup> boot({
    DashSettings? dash,
    Map<String, Object?>? bundled,
    LegacySettings settings = const LegacySettings(),
  }) =>
      prepareCartStartup(
          supportDirectory: () async => dir,
          bundled:
              bundled ?? jsonDecode(loadProfileJson()) as Map<String, Object?>,
          bundledProfile: loadProfile(),
          sources: const SourceConfig(),
          settings: settings,
          readLegacy: () async => const LegacyLogState(),
          busyWait: const Duration(milliseconds: 20),
          attachWatering: dash?.attachWatering);

  void disposeAtEnd(CartStartup result) {
    addTearDown(result.log.dispose);
    addTearDown(result.trip.dispose);
  }

  test('an active publisher leaves the dashboard available', () async {
    final guard = sqlite3.open('${dir.path}/$cartLogFile.init');
    addTearDown(guard.dispose);
    guard.execute('BEGIN EXCLUSIVE');
    final started = Stopwatch()..start();
    final result = await boot();
    disposeAtEnd(result);
    expect(started.elapsed, lessThan(const Duration(seconds: 4)));
    expect(result.log.store, isA<MemoryLogStore>());
    expect(result.storageIssue, contains('locked'));
    expect(File('${dir.path}/$cartLogFile').existsSync(), isFalse);
    guard.execute('ROLLBACK');
  });

  for (final suffix in ['-wal', '-shm', '-journal']) {
    test('a legacy $suffix without its main file remains recoverable',
        () async {
      final journal = File('${dir.path}/$legacyLogFile$suffix')
        ..writeAsBytesSync([2, 3, 4]);
      final result = await boot();
      disposeAtEnd(result);
      expect(result.log.store, isA<MemoryLogStore>());
      expect(result.storageIssue, contains('journal remains'));
      expect(journal.readAsBytesSync(), [2, 3, 4]);
      expect(File('${dir.path}/$cartLogFile').existsSync(), isFalse);
    });
  }

  test('an unknown legacy schema is preserved without publishing a new log',
      () async {
    final path = '${dir.path}/$legacyLogFile';
    sqlite3.open(path)
      ..userVersion = 777
      ..dispose();
    final before = File(path).readAsBytesSync();
    final result = await boot();
    disposeAtEnd(result);
    expect(result.storageIssue, contains('schema 777'));
    expect(File(path).readAsBytesSync(), before);
    expect(File('${dir.path}/$cartLogFile').existsSync(), isFalse);
  });

  test('an unreadable legacy field does not prevent temporary startup',
      () async {
    final result = await boot(
      bundled: {'battery': 'wrong type'},
      settings: const LegacySettings(chargerId: 'A', chargerName: '  '),
    );
    disposeAtEnd(result);
    expect(result.storageIssue, isNotNull);
    expect(result.profile.battery.ratedAh, loadProfile().battery.ratedAh);
    expect(result.setup.charger.bleId, 'A');
    expect(result.setup.charger.bleName, isNull);
  });

  for (final field in ['total', 'watering']) {
    test('unreadable $field preserves the prior writer and starts temporarily',
        () async {
      final settings = DashSettings.memory();
      addTearDown(settings.dispose);
      final original = await boot(dash: settings);
      disposeAtEnd(original);
      expect(original.storageIssue, isNull);
      final writer = original.log.writer;
      if (field == 'total') {
        writer.putCartState({field: '{'});
      } else {
        writer.putPackState({field: '{'});
      }

      final restarted = await boot(dash: settings);
      disposeAtEnd(restarted);
      expect(restarted.storageIssue, contains('FormatException'));
      expect(restarted.log.store, isA<MemoryLogStore>());
      expect(restarted.trip.meter.toJson()['total'], isNotNull);
      writer.putCartState({'prior_writer_probe': 'survived'});
      expect(writer.cartState()['prior_writer_probe'], 'survived');
      final state = field == 'total' ? writer.cartState() : writer.packState();
      expect(state[field], '{');
    });
  }
}
