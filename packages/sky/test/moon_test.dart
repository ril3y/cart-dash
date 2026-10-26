// The moon against published values.
import 'package:sky/sky.dart';
import 'package:test/test.dart';

/// [a] and [b] as phases, the short way round (0.99 is near 0.01).
double phaseGap(double a, double b) {
  final d = (a - b).abs() % 1;
  return d > .5 ? 1 - d : d;
}

void main() {
  test('Meeus example 48.a: 1992 April 12, 0h: 67.86 % lit, waxing', () {
    // Meeus, Astronomical Algorithms (2nd ed.), ch. 48: k = 0.6786.
    final m = moonPhase(DateTime.utc(1992, 4, 12));
    expect(m.illumination, closeTo(.6786, .005));
    expect(m.waxing, isTrue);
    expect(m.name, MoonPhaseName.waxingGibbous);
  });

  // USNO "Phases of the Moon" (aa.usno.navy.mil/api/moon/phases/date,
  // 2024-04-01, UTC). An hour of error is 0.0014 of a lunation.
  final usno = [
    ('Last quarter', DateTime.utc(2024, 4, 2, 3, 15), .75, .5),
    ('New moon (the eclipse)', DateTime.utc(2024, 4, 8, 18, 21), 0.0, 0.0),
    ('First quarter', DateTime.utc(2024, 4, 15, 19, 13), .25, .5),
    ('Full moon', DateTime.utc(2024, 4, 23, 23, 49), .5, 1.0),
  ];
  for (final (name, at, phase, lit) in usno) {
    test('USNO $name ${at.toIso8601String()}', () {
      final m = moonPhase(at);
      expect(phaseGap(m.phase, phase), lessThan(.002), reason: '$m');
      expect(m.illumination, closeTo(lit, .02), reason: '$m');
    });
  }

  test('names around the month', () {
    final names = [
      for (final p in [0.0, .1, .26, .4, .5, .6, .74, .9, .98])
        MoonPhaseName.of(p)
    ];
    expect(names, [
      MoonPhaseName.newMoon,
      MoonPhaseName.waxingCrescent,
      MoonPhaseName.firstQuarter,
      MoonPhaseName.waxingGibbous,
      MoonPhaseName.fullMoon,
      MoonPhaseName.waningGibbous,
      MoonPhaseName.lastQuarter,
      MoonPhaseName.waningCrescent,
      MoonPhaseName.newMoon,
    ]);
    expect(MoonPhaseName.waningGibbous.label, 'Waning gibbous');
  });

  test('USNO one-day data: Tampa 2024-12-21 is waning gibbous', () {
    // aa.usno.navy.mil/api/rstt/oneday: "Waning Gibbous", last quarter on
    // the 22nd at 22:18 UTC.
    final m = moonPhase(DateTime.utc(2024, 12, 21, 17));
    expect(m.waxing, isFalse);
    expect(m.name, MoonPhaseName.waningGibbous);
    expect(m.illumination, inInclusiveRange(.5, .75));
  });
}
