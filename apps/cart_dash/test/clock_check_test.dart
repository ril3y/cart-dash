import 'dart:async';

import 'package:cart_dash/src/control/notice_center.dart';
import 'package:cart_dash/src/time/clock_check.dart';
import 'package:cart_dash/src/time/system_time.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

class _FakeTime implements SystemTime {
  SystemTimeStatus next = const SystemTimeStatus();
  int reads = 0;

  @override
  Future<SystemTimeStatus> status() async {
    reads++;
    return next;
  }

  @override
  Future<SetZoneResult> setZone(String id) async =>
      const SetZoneResult(ok: false);

  @override
  Future<bool> openDateSettings() async => false;
}

final real = DateTime.utc(2026, 12, 14, 21);

class _SlowTime extends _FakeTime {
  final done = Completer<SystemTimeStatus>();
  SystemTimeStatus? then;
  @override
  Future<SystemTimeStatus> status() {
    reads++;
    final n = then;
    return n != null ? Future.value(n) : done.future;
  }
}

SystemTimeStatus reading(Duration systemOff, {DateTime? rtc}) =>
    SystemTimeStatus(utc: real.add(systemOff), rtc: rtc ?? real);

void main() {
  group('ClockCheck', () {
    late DateTime sys;
    late Duration mono;
    late ClockCheck c;
    setUp(() {
      sys = real;
      mono = Duration.zero;
      c = ClockCheck(_FakeTime(), systemNow: () => sys, monotonic: () => mono);
    });

    /// Time passes: the system clock (when running) and the stopwatch.
    void pass(Duration d, {bool systemRuns = true}) {
      if (systemRuns) sys = sys.add(d);
      mono += d;
    }

    test('agreeing clocks: ok, now is the system clock', () {
      c.apply(reading(const Duration(minutes: 4)));
      expect(c.quality, ClockQuality.ok);
      expect(c.skew, Duration.zero);
      expect(c.now(), real);
    });

    test(
        'the K706 after a week off: the system clock 7 d 14 h behind, now '
        'follows the hardware clock', () {
      const behind = Duration(days: -7, hours: -14);
      sys = real.add(behind);
      c.apply(reading(behind));
      expect(c.quality, ClockQuality.off);
      expect(c.skew, behind);
      expect(c.now().toUtc(), real);
      // Time passes: still right.
      pass(const Duration(minutes: 5));
      expect(c.now().toUtc(), real.add(const Duration(minutes: 5)));
      expect(skewText(c.skew), '7 d 14 h');
    });

    test(
        'review 2026-12-14 (Codex probe): Android sets its clock before the '
        'next check: the correction is not applied twice', () {
      const behind = Duration(days: -7);
      sys = real.add(behind);
      c.apply(reading(behind));
      expect(c.now().toUtc(), real);
      // Network time fixes the system clock; no check has run yet.
      sys = real;
      pass(const Duration(seconds: 5));
      expect(c.now().toUtc(), real.add(const Duration(seconds: 5)));
      // The next check sees them agree.
      c.apply(reading(const Duration(seconds: 5),
          rtc: real.add(const Duration(seconds: 5))));
      expect(c.quality, ClockQuality.ok);
      expect(c.now(), sys);
    });

    test('confirmed: verified and within 30 s, stricter than ok', () {
      expect(c.confirmed, isFalse, reason: 'no reading yet');
      c.apply(reading(const Duration(seconds: 20)));
      expect(c.confirmed, isTrue);
      // Codex probe: 9 min behind is still "ok" (no notice) but not
      // confirmed: history matching allows only about 4 min.
      sys = real.subtract(const Duration(minutes: 9));
      c.apply(reading(const Duration(minutes: -9)));
      expect(c.quality, ClockQuality.ok);
      expect(c.confirmed, isFalse);
      sys = real;
      c.apply(reading(Duration.zero));
      expect(c.confirmed, isTrue);
      // Codex probe: the system clock is set 3 days off right after a
      // good reading: caught at once, not at the next poll.
      sys = sys.add(const Duration(days: 3));
      expect(c.confirmed, isFalse);
      expect(c.verifiedNow()!.toUtc(), real,
          reason: 'the hardware projection ignores the system clock');
      sys = sys.subtract(const Duration(days: 3));
      expect(c.confirmed, isTrue);
      // Time passes on both: still confirmed, projection follows.
      pass(const Duration(seconds: 50));
      expect(c.confirmed, isTrue);
      expect(c.verifiedNow()!.toUtc(), real.add(const Duration(seconds: 50)));
      // No reading for longer than trustFor: not confirmed any more.
      pass(c.trustFor);
      expect(c.confirmed, isFalse);
      expect(c.verifiedNow(), isNull);
    });

    test('verifiedNow while 9 min off and still "ok": the real time', () {
      sys = real.subtract(const Duration(minutes: 9));
      c.apply(reading(const Duration(minutes: -9)));
      expect(c.quality, ClockQuality.ok);
      expect(c.now(), sys, reason: 'the shown clock is the system one');
      expect(c.verifiedNow()!.toUtc(), real);
    });

    test('a failed read keeps the known correction', () {
      const behind = Duration(days: -2);
      sys = real.add(behind);
      c.apply(reading(behind));
      c.apply(const SystemTimeStatus()); // the channel failed
      expect(c.quality, ClockQuality.off);
      expect(c.now().toUtc(), real);
    });

    test('ahead counts too (signed)', () {
      c.apply(reading(const Duration(hours: 3)));
      expect(c.quality, ClockQuality.off);
      expect(c.skew, const Duration(hours: 3));
    });

    test('hysteresis: off until within 2 min, then ok until 10 min', () {
      c.apply(reading(const Duration(minutes: -30)));
      expect(c.quality, ClockQuality.off);
      c.apply(reading(const Duration(minutes: -5)));
      expect(c.quality, ClockQuality.off, reason: 'not yet within 2 min');
      expect(c.skew, const Duration(minutes: -5));
      c.apply(reading(const Duration(seconds: -20)));
      expect(c.quality, ClockQuality.ok);
      expect(c.skew, Duration.zero);
      c.apply(reading(const Duration(minutes: 9)));
      expect(c.quality, ClockQuality.ok, reason: 'under 10 min');
    });

    test('no or implausible hardware clock: unknown, system clock as is', () {
      c.apply(SystemTimeStatus(utc: real));
      expect(c.quality, ClockQuality.unknown);
      c.apply(reading(const Duration(days: -3), rtc: DateTime.utc(2000)));
      expect(c.quality, ClockQuality.unknown, reason: 'RTC lost its time');
      expect(c.now(), real);
    });

    test('the first check is bounded', () async {
      final slow = _SlowTime();
      final cc = ClockCheck(slow,
          systemNow: () => sys, readTimeout: const Duration(milliseconds: 20));
      await cc.first();
      expect(cc.quality, ClockQuality.unknown);
      // A late answer to the abandoned read is ignored ...
      slow.done.complete(reading(const Duration(days: -1)));
      await pumpEventQueue();
      expect(cc.quality, ClockQuality.unknown);
      // ... and review 2026-12-14 (Codex probe): the hung read does not
      // block later checks; the next one answers.
      slow.then = reading(const Duration(days: -1));
      await cc.check();
      expect(cc.quality, ClockQuality.off);
      cc.dispose();
    });

    test(
        'review 2026-12-14 (Codex probe): a reading with the system clock '
        'but no hardware clock keeps the correction; trust lapses', () {
      const behind = Duration(days: -7);
      sys = real.add(behind);
      c.apply(reading(behind));
      expect(c.verified, isTrue);
      c.apply(SystemTimeStatus(utc: sys)); // the RTC read failed
      expect(c.quality, ClockQuality.off);
      expect(c.now().toUtc(), real);
      pass(const Duration(minutes: 3));
      expect(c.verified, isFalse, reason: 'no good reading for 3 min');
      expect(c.now().toUtc(), real.add(const Duration(minutes: 3)));
      // A good reading restores trust.
      c.apply(reading(behind, rtc: real.add(const Duration(minutes: 3))));
      expect(c.verified, isTrue);
    });

    test(
        'review 2026-12-14 (Codex probe): a read started before the sleep '
        'cannot verify after it; a fresh read does', () async {
      final slow = _SlowTime();
      final cc = ClockCheck(slow,
          systemNow: () => sys,
          monotonic: () => mono,
          floor: DateTime.utc(2026));
      cc.apply(reading(Duration.zero));
      expect(cc.verified, isTrue);
      unawaited(cc.check()); // under way when the unit sleeps
      pass(const Duration(hours: 8), systemRuns: false);
      slow.then = reading(const Duration(hours: -8),
          rtc: real.add(const Duration(hours: 8)));
      final r = cc.resumed();
      expect(cc.verified, isFalse);
      // The pre-sleep answer lands: ignored.
      slow.done.complete(reading(Duration.zero));
      await pumpEventQueue();
      await r;
      expect(slow.reads, 2, reason: 'a fresh read after the resume');
      expect(cc.verified, isTrue);
      expect(cc.quality, ClockQuality.off);
      expect(cc.now().toUtc(), real.add(const Duration(hours: 8)));
      cc.dispose();
    });

    test(
        'review 2026-12-14 (Codex probe): right before the sleep, no answer '
        'after it: lost (a unit without a hardware clock never is)', () async {
      final slow = _SlowTime();
      final cc = ClockCheck(slow,
          systemNow: () => sys,
          monotonic: () => mono,
          readTimeout: const Duration(milliseconds: 20));
      cc.apply(reading(Duration.zero));
      expect((cc.quality, cc.lost), (ClockQuality.ok, false));
      final r = cc.resumed();
      expect(cc.lost, isFalse, reason: 'still within the read timeout');
      pass(const Duration(seconds: 1));
      await r; // times out
      expect(cc.lost, isTrue);
      cc.dispose();
      final none = ClockCheck(slow,
          systemNow: () => sys,
          monotonic: () => mono,
          readTimeout: const Duration(milliseconds: 20));
      pass(const Duration(minutes: 5));
      expect(none.lost, isFalse);
      none.dispose();
    });

    test('a resume is unverified until a good reading', () async {
      const behind = Duration(days: -1);
      sys = real.add(behind);
      final t = _FakeTime()..next = reading(behind);
      final cc = ClockCheck(t, systemNow: () => sys, monotonic: () => mono)
        ..apply(reading(behind));
      expect(cc.verified, isTrue);
      final r = cc.resumed();
      expect(cc.verified, isFalse);
      await r; // the hardware clock answers
      expect(cc.verified, isTrue);
      cc.dispose();
    });

    test('overlapping checks share one read', () async {
      final t = _FakeTime()..next = reading(Duration.zero);
      final cc = ClockCheck(t, systemNow: () => sys);
      await Future.wait([cc.check(), cc.check(), cc.check()]);
      expect(t.reads, 1);
      expect(cc.quality, ClockQuality.ok);
      cc.dispose();
    });

    test('no SystemTime (not a head unit): never checks', () {
      final cc = ClockCheck(null, systemNow: () => sys)..start();
      expect(cc.quality, ClockQuality.unknown);
      cc.dispose();
    });
  });

  testWidgets(
      'the dash posts a notice while the clock is off, removes it '
      'once it is right', (tester) async {
    final check = ClockCheck(_FakeTime(),
        systemNow: () => kNow, floor: DateTime.utc(2026));
    final c = controllerFor(FakeBackend(values: parked()), clockCheck: check);
    await pumpDash(tester, c);
    expect(c.notices.byKey('clock.off'), isNull);
    check.apply(SystemTimeStatus(
        utc: kNow.toUtc(),
        rtc: kNow.toUtc().add(const Duration(days: 1, hours: 2))));
    final n = c.notices.byKey('clock.off');
    expect(n?.title, 'Clock is 1 d 2 h behind');
    expect(n?.severity, NoticeSeverity.attention);
    check.apply(SystemTimeStatus(utc: kNow.toUtc(), rtc: kNow.toUtc()));
    expect(c.notices.byKey('clock.off'), isNull);
    c.dispose();
  });
}
