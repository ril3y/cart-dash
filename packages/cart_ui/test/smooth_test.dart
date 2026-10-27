import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SmoothNumber', () {
    late List<double?> seen;

    Widget at(double? v, {double? snapDelta, bool snap = false}) =>
        SmoothNumber(
          value: v,
          snapDelta: snapDelta,
          snap: snap,
          builder: (context, x) {
            seen.add(x);
            return const SizedBox();
          },
        );

    setUp(() => seen = []);

    testWidgets('first value shows at once', (tester) async {
      await tester.pumpWidget(at(12));
      expect(seen, [12]);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets(
        'eases through in-between values without overshoot, then '
        'stops ticking', (tester) async {
      await tester.pumpWidget(at(0));
      await tester.pumpWidget(at(10));
      expect(seen.last, 0, reason: 'starts from the shown value');
      final path = <double>[];
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        path.add(seen.last!);
      }
      expect(path.last, greaterThan(0));
      expect(path.last, lessThan(10));
      for (var i = 1; i < path.length; i++) {
        expect(path[i], greaterThanOrEqualTo(path[i - 1]));
      }
      // ~130 ms time constant: about 63 % of the way after 130 ms.
      await tester.pumpAndSettle();
      expect(seen.last, 10);
      expect(seen.every((v) => v! <= 10), isTrue);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('a new target mid-way keeps moving from where it is',
        (tester) async {
      await tester.pumpWidget(at(0));
      await tester.pumpWidget(at(10));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 100));
      final mid = seen.last!;
      expect(mid, inExclusiveRange(0, 10));
      await tester.pumpWidget(at(20));
      expect(seen.last, mid, reason: 'no jump on a new target');
      await tester.pumpAndSettle();
      expect(seen.last, 20);
    });

    testWidgets('big jumps, snap and null show at once', (tester) async {
      await tester.pumpWidget(at(0, snapDelta: 5));
      await tester.pumpWidget(at(30, snapDelta: 5));
      expect(seen.last, 30);
      await tester.pumpWidget(at(31, snap: true));
      expect(seen.last, 31);
      await tester.pumpWidget(at(null));
      expect(seen.last, isNull);
      await tester.pumpWidget(at(40));
      expect(seen.last, 40, reason: 'first value after null');
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('debugDisable shows targets at once', (tester) async {
      SmoothNumber.debugDisable = true;
      addTearDown(() => SmoothNumber.debugDisable = false);
      await tester.pumpWidget(at(0));
      await tester.pumpWidget(at(10));
      expect(seen.last, 10);
    });
  });
}
