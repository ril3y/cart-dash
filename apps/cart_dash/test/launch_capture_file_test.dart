import 'dart:convert';
import 'dart:io';

import 'package:cart_dash/src/controller/launch_capture_file.dart';
import 'package:flutter_test/flutter_test.dart';

// The read-only controller capture's file side: one request (a flag over
// adb) gives one capture file; bounded in time and size; an app restart
// never restarts or overwrites a capture.
void main() {
  late Directory dir;
  late DateTime now;
  late Duration mono;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('launch_capture');
    now = DateTime(2026, 11, 26, 13);
    mono = Duration.zero;
  });
  tearDown(() => dir.deleteSync(recursive: true));

  LaunchCaptureFile capture({int maxBytes = 1 << 20, int flushEvery = 1}) =>
      LaunchCaptureFile(dir.path,
          maxBytes: maxBytes,
          flushEvery: flushEvery,
          clock: () => now,
          monotonic: () => mono);

  List<File> captures() => dir
      .listSync()
      .whereType<File>()
      .where((f) => f.path.contains('launch_capture-'))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));

  List<Map<String, Object?>> lines(File f) => [
        for (final l in f.readAsLinesSync())
          jsonDecode(l) as Map<String, Object?>
      ];

  test('no flag: not requested; begin consumes the flag', () {
    final f = capture();
    expect(f.requested, isFalse);
    f.flag.createSync();
    expect(f.requested, isTrue);
    expect(f.begin({'table': 'TFW-P0301'}), isTrue);
    expect(f.flag.existsSync(), isFalse, reason: 'one request, one capture');
    expect(f.requested, isFalse);
  });

  test('a capture file: header, records, end line with the summary', () {
    final f = capture();
    f.flag.createSync();
    f.begin({'table': 'TFW-P0301'});
    expect(f.record({'c': 1}), isTrue);
    expect(f.record({'c': 2}), isTrue);
    f.end('sink ended', {'records': 2});
    final l = lines(captures().single);
    expect((l.first['header']! as Map)['table'], 'TFW-P0301');
    expect(l.sublist(1, 3).map((r) => r['c']), [1, 2]);
    expect(l.last['end'], 'sink ended');
    expect((l.last['summary']! as Map)['records'], 2);
  });

  test('each request is its own file; the old one is kept', () {
    final f = capture();
    f.flag.createSync();
    f.begin({'n': 1});
    f.record({'c': 1});
    f.end('sink ended', {});
    now = now.add(const Duration(minutes: 1));
    f.flag.createSync();
    f.begin({'n': 2});
    f.end('stopped', {});
    final files = captures();
    expect(files, hasLength(2));
    expect((lines(files.first).first['header']! as Map)['n'], 1);
    expect(lines(files.first), hasLength(3), reason: 'untouched');
  });

  test('app restart mid-capture: the file is intact and nothing restarts', () {
    final a = capture();
    a.flag.createSync();
    a.begin({'n': 1});
    a.record({'c': 1});
    // The process dies here (no end). A new instance on the same directory:
    final b = capture();
    expect(b.requested, isFalse, reason: 'the request was consumed');
    expect(lines(captures().single).map((r) => r['c']), [null, 1]);
  });

  test(
      'ends after 15 minutes of monotonic time (a wall-clock jump does not '
      'end it) and at the size cap, saying which', () {
    final f = capture();
    f.flag.createSync();
    f.begin({});
    now = now.add(const Duration(hours: 5)); // wall clock jumps
    expect(f.record({'c': 1}), isTrue);
    mono += const Duration(minutes: 15);
    expect(f.record({'c': 2}), isFalse);
    expect(f.stopReason, 'time limit');

    final g = capture(maxBytes: 200);
    g.flag.createSync();
    g.begin({});
    expect(g.record({'x': 'a' * 300}), isFalse);
    expect(g.stopReason, 'size limit');
  });

  test('a stop flag ends it, is consumed, and says so', () {
    final f = capture();
    f.flag.createSync();
    f.begin({});
    expect(f.record({'c': 1}), isTrue);
    f.stopFlag.createSync();
    expect(f.record({'c': 2}), isFalse);
    expect(f.stopReason, 'stop requested');
    expect(f.stopFlag.existsSync(), isFalse);
  });

  test('two captures in the same second (even fresh instances) never collide',
      () {
    final a = capture();
    a.flag.createSync();
    a.begin({'id': 1});
    a.end('stopped', {});
    final b = capture(); // same injected time, new instance
    b.flag.createSync();
    b.begin({'id': 2});
    b.end('stopped', {});
    final ids = [
      for (final f in captures()) (lines(f).first['header']! as Map)['id']
    ]..sort();
    expect(ids, [1, 2]);
  });

  test('a clock that went back never prunes the running capture', () {
    final f = capture();
    for (var i = 0; i < 5; i++) {
      now = now.add(const Duration(minutes: 1));
      f.flag.createSync();
      f.begin({'n': i});
      f.end('stopped', {});
    }
    now = DateTime(2020); // the clock rolls back behind every file
    f.flag.createSync();
    f.begin({'n': 'active'});
    final active = f.current!;
    expect(active.existsSync(), isTrue);
    expect(captures(), hasLength(5));
    f.record({'c': 1});
    f.end('stopped', {});
    final l = lines(active);
    expect((l.first['header']! as Map)['n'], 'active');
    expect(l[1]['c'], 1);
  });

  test('batches: records reach the file every flushEvery records and at end',
      () {
    final f = capture(flushEvery: 3);
    f.flag.createSync();
    f.begin({});
    f.record({'c': 1});
    f.record({'c': 2});
    expect(lines(captures().single), hasLength(1), reason: 'header only');
    f.record({'c': 3});
    expect(lines(captures().single), hasLength(4));
    f.record({'c': 4});
    f.end('stopped', {});
    expect(lines(captures().single), hasLength(6));
  });

  test('keeps the newest five captures', () {
    final f = capture();
    for (var i = 0; i < 7; i++) {
      now = now.add(const Duration(minutes: 1));
      f.flag.createSync();
      f.begin({'n': i});
      f.end('stopped', {});
    }
    final files = captures();
    expect(files, hasLength(5));
    expect((lines(files.first).first['header']! as Map)['n'], 2);
  });
}
