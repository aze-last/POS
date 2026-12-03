// ignore_for_file: deprecated_member_use, depend_on_referenced_packages
import 'package:matcher/expect.dart';
import 'package:pos/domain/services/batch_cost_calculator.dart';
import 'package:test_api/test_api.dart';

void main() {
  group('BatchCostCalculator Domain Tests', () {
    test(
      'computeCostPerKgFromTotal rounds half-up in pure integer centavos',
      () {
        // P320.00 (32000) for 20 kg (20000 g) = P16.00/kg (1600)
        expect(
          BatchCostCalculator.computeCostPerKgFromTotal(
            totalCostCentavos: 32000,
            grams: 20000,
          ),
          equals(1600),
        );

        // P100.00 (10000) for 3 kg (3000 g) = 3333.33... -> 3333
        expect(
          BatchCostCalculator.computeCostPerKgFromTotal(
            totalCostCentavos: 10000,
            grams: 3000,
          ),
          equals(3333),
        );

        // P200.00 (20000) for 3 kg (3000 g) = 6666.66... -> 6667
        expect(
          BatchCostCalculator.computeCostPerKgFromTotal(
            totalCostCentavos: 20000,
            grams: 3000,
          ),
          equals(6667),
        );
      },
    );

    test('computeWeightedAverageCostPerKg handles user scenario: 20kg @ P16 + 80kg @ P15 = P15.20', () {
      final batches = [
        const BatchStockSnapshot(
          id: 'b1',
          initialGrams: 20000,
          remainingGrams: 20000,
          costPerKgCentavos: 1600,
        ),
        const BatchStockSnapshot(
          id: 'b2',
          initialGrams: 80000,
          remainingGrams: 80000,
          costPerKgCentavos: 1500,
        ),
      ];

      expect(
        BatchCostCalculator.computeWeightedAverageCostPerKg(batches),
        equals(1520), // P15.20/kg
      );
    });

    test('computeWeightedAverageCostPerKg ignores depleted batches and returns null when empty', () {
      expect(
        BatchCostCalculator.computeWeightedAverageCostPerKg(const []),
        isNull,
      );

      final depletedOnly = [
        const BatchStockSnapshot(
          id: 'b1',
          initialGrams: 20000,
          remainingGrams: 0,
          costPerKgCentavos: 1600,
        ),
      ];
      expect(
        BatchCostCalculator.computeWeightedAverageCostPerKg(depletedOnly),
        isNull,
      );

      final mixedWithDepleted = [
        const BatchStockSnapshot(
          id: 'b1',
          initialGrams: 20000,
          remainingGrams: 0,
          costPerKgCentavos: 1600,
        ),
        const BatchStockSnapshot(
          id: 'b2',
          initialGrams: 50000,
          remainingGrams: 50000,
          costPerKgCentavos: 1400,
        ),
      ];
      expect(
        BatchCostCalculator.computeWeightedAverageCostPerKg(mixedWithDepleted),
        equals(1400),
      );
    });

    test('allocateBatchDeduction distributes grams proportionally via largest-remainder and preserves mix', () {
      final batches = [
        const BatchStockSnapshot(
          id: 'b1',
          initialGrams: 20000,
          remainingGrams: 20000,
          costPerKgCentavos: 1600,
        ),
        const BatchStockSnapshot(
          id: 'b2',
          initialGrams: 80000,
          remainingGrams: 80000,
          costPerKgCentavos: 1500,
        ),
      ];

      // Selling 10,000 g (10 kg) deducts 2,000 g from batch 1 and 8,000 g from batch 2
      final deductions = BatchCostCalculator.allocateBatchDeduction(
        batches: batches,
        gramsToDeduct: 10000,
      );
      expect(deductions['b1'], equals(2000));
      expect(deductions['b2'], equals(8000));

      // Non-even deduction: 1,001 g across 3 equal batches sums exactly to 1,001 g
      final threeBatches = [
        const BatchStockSnapshot(
          id: 'b1',
          initialGrams: 5000,
          remainingGrams: 5000,
          costPerKgCentavos: 1500,
        ),
        const BatchStockSnapshot(
          id: 'b2',
          initialGrams: 5000,
          remainingGrams: 5000,
          costPerKgCentavos: 1600,
        ),
        const BatchStockSnapshot(
          id: 'b3',
          initialGrams: 5000,
          remainingGrams: 5000,
          costPerKgCentavos: 1700,
        ),
      ];
      final d3 = BatchCostCalculator.allocateBatchDeduction(
        batches: threeBatches,
        gramsToDeduct: 1001,
      );
      expect(d3.values.fold<int>(0, (s, v) => s + v), equals(1001));
    });

    test(
      'allocateBatchDeduction clamps to available stock without going negative',
      () {
        final batches = [
          const BatchStockSnapshot(
            id: 'b1',
            initialGrams: 2000,
            remainingGrams: 2000,
            costPerKgCentavos: 1600,
          ),
          const BatchStockSnapshot(
            id: 'b2',
            initialGrams: 3000,
            remainingGrams: 3000,
            costPerKgCentavos: 1500,
          ),
        ];

        // Deducting 10,000 g when only 5,000 g is tracked empties both batches cleanly
        final deductions = BatchCostCalculator.allocateBatchDeduction(
          batches: batches,
          gramsToDeduct: 10000,
        );
        expect(deductions['b1'], equals(2000));
        expect(deductions['b2'], equals(3000));
      },
    );

    test('allocateBatchRestoration restores grams proportionally up to initialGrams headroom', () {
      final batches = [
        const BatchStockSnapshot(
          id: 'b1',
          initialGrams: 20000,
          remainingGrams: 18000, // headroom: 2000
          costPerKgCentavos: 1600,
        ),
        const BatchStockSnapshot(
          id: 'b2',
          initialGrams: 80000,
          remainingGrams: 72000, // headroom: 8000
          costPerKgCentavos: 1500,
        ),
      ];

      final restored = BatchCostCalculator.allocateBatchRestoration(
        batches: batches,
        gramsToRestore: 5000,
      );
      expect(restored['b1'], equals(1000));
      expect(restored['b2'], equals(4000));

      // Restoring more than total headroom caps cleanly at headroom
      final overRestored = BatchCostCalculator.allocateBatchRestoration(
        batches: batches,
        gramsToRestore: 25000,
      );
      expect(overRestored['b1'], equals(2000));
      expect(overRestored['b2'], equals(8000));
    });
  });
}
