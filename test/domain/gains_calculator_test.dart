// ignore_for_file: deprecated_member_use, depend_on_referenced_packages
import 'package:matcher/expect.dart';
import 'package:pos/domain/services/gains_calculator.dart';
import 'package:pos/domain/utils/formatters.dart';
import 'package:test_api/test_api.dart';

void main() {
  group('GainsCalculator Domain Tests', () {
    test('computeGainBasisPoints handles zero or negative capital safely', () {
      expect(
        GainsCalculator.computeGainBasisPoints(
          gainCentavos: 5000,
          capitalCentavos: 0,
        ),
        equals(0),
      );
      expect(
        GainsCalculator.computeGainBasisPoints(
          gainCentavos: 5000,
          capitalCentavos: -100,
        ),
        equals(0),
      );
    });

    test('computeGainBasisPoints computes positive and negative basis points with half-up rounding', () {
      // 1200 gain on 3000 capital = 40.00% = 4000 bps
      expect(
        GainsCalculator.computeGainBasisPoints(
          gainCentavos: 1200,
          capitalCentavos: 3000,
        ),
        equals(4000),
      );

      // 1 on 20000 = 0.5 bps -> half-up rounds to 1 bps
      expect(
        GainsCalculator.computeGainBasisPoints(
          gainCentavos: 1,
          capitalCentavos: 20000,
        ),
        equals(1),
      );

      // -1 on 20000 = -0.5 bps -> half-up away from zero to -1 bps
      expect(
        GainsCalculator.computeGainBasisPoints(
          gainCentavos: -1,
          capitalCentavos: 20000,
        ),
        equals(-1),
      );

      // -1500 loss on 3000 capital = -50.00% = -5000 bps
      expect(
        GainsCalculator.computeGainBasisPoints(
          gainCentavos: -1500,
          capitalCentavos: 3000,
        ),
        equals(-5000),
      );
    });

    test(
      'calculateSoldCapitalVsGain computes gross/net gain and percentages',
      () {
        // Sales: P500.00 (50000), Capital Sold: P300.00 (30000)
        // Spoilage: P20.00 (2000), Other Expenses: P30.00 (3000)
        // Gross Gain: P200.00 (20000) -> 20000 / 30000 = 6667 bps (66.7%)
        // Net Gain: 20000 - 2000 - 3000 = 15000 (P150.00) -> 15000 / 30000 = 5000 bps (50.0%)
        final summary = GainsCalculator.calculateSoldCapitalVsGain(
          salesCentavos: 50000,
          capitalSoldCentavos: 30000,
          spoilageCentavos: 2000,
          otherExpensesCentavos: 3000,
        );

        expect(summary.salesCentavos, equals(50000));
        expect(summary.capitalSoldCentavos, equals(30000));
        expect(summary.grossGainCentavos, equals(20000));
        expect(summary.spoilageCentavos, equals(2000));
        expect(summary.otherExpensesCentavos, equals(3000));
        expect(summary.totalLossesAndExpensesCentavos, equals(5000));
        expect(summary.netGainCentavos, equals(15000));
        expect(summary.grossGainBasisPoints, equals(6667));
        expect(summary.netGainBasisPoints, equals(5000));
        expect(summary.isNetLoss, isFalse);
      },
    );

    test('calculateSoldCapitalVsGain handles loss day accurately', () {
      final summary = GainsCalculator.calculateSoldCapitalVsGain(
        salesCentavos: 20000,
        capitalSoldCentavos: 15000,
        spoilageCentavos: 5000,
        otherExpensesCentavos: 3000,
      );

      // Gross gain = 5000, Net gain = 5000 - 5000 - 3000 = -3000 (-20.0% = -2000 bps)
      expect(summary.grossGainCentavos, equals(5000));
      expect(summary.netGainCentavos, equals(-3000));
      expect(summary.netGainBasisPoints, equals(-2000));
      expect(summary.isNetLoss, isTrue);
    });

    test('calculateRestockRecovery tracks unrecovered, break-even, and surplus states', () {
      // Unrecovered: Restock P5,000 (500000), Sales P4,200 (420000), Other Exp P200 (20000)
      // Cash after expenses = 400000; delta = -100000; recovery = 8000 bps (80.0%)
      final partial = GainsCalculator.calculateRestockRecovery(
        restockCapitalCentavos: 500000,
        salesCentavos: 420000,
        capitalSoldCentavos: 280000,
        spoilageCentavos: 10000,
        otherExpensesCentavos: 20000,
      );

      expect(partial.cashAfterExpensesCentavos, equals(400000));
      expect(partial.recoveryDeltaCentavos, equals(-100000));
      expect(partial.recoveryBasisPoints, equals(8000));
      expect(partial.isRecovered, isFalse);
      expect(partial.netGainCentavos, equals(110000));

      // Exact break-even: Restock P5,000, Sales P5,200, Other Exp P200 -> Cash = 500000
      final breakeven = GainsCalculator.calculateRestockRecovery(
        restockCapitalCentavos: 500000,
        salesCentavos: 520000,
        capitalSoldCentavos: 350000,
        spoilageCentavos: 0,
        otherExpensesCentavos: 20000,
      );

      expect(breakeven.recoveryDeltaCentavos, equals(0));
      expect(breakeven.recoveryBasisPoints, equals(10000));
      expect(breakeven.isRecovered, isTrue);

      // Surplus: Restock P5,000, Sales P6,500, Other Exp P250 -> Cash = 625000 (+125000, 125.0%)
      final surplus = GainsCalculator.calculateRestockRecovery(
        restockCapitalCentavos: 500000,
        salesCentavos: 650000,
        capitalSoldCentavos: 400000,
        spoilageCentavos: 15000,
        otherExpensesCentavos: 25000,
      );

      expect(surplus.cashAfterExpensesCentavos, equals(625000));
      expect(surplus.recoveryDeltaCentavos, equals(125000));
      expect(surplus.recoveryBasisPoints, equals(12500));
      expect(surplus.isRecovered, isTrue);
      expect(surplus.netGainCentavos, equals(210000));
    });

    test('formatBasisPointsPercent formats positive, zero, and negative tenths cleanly', () {
      expect(formatBasisPointsPercent(0), equals('0.0%'));
      expect(formatBasisPointsPercent(4000), equals('40.0%'));
      expect(
        formatBasisPointsPercent(6667, includePlus: true),
        equals('+66.7%'),
      );
      expect(
        formatBasisPointsPercent(12500, includePlus: true),
        equals('+125.0%'),
      );
      expect(formatBasisPointsPercent(-2000), equals('-20.0%'));
      expect(
        formatBasisPointsPercent(-1235, includePlus: true),
        equals('-12.4%'),
      );
    });
  });
}
