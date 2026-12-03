// Pure-Dart weighted-average supplier batch costing and proportional
// inventory depletion/restoration logic. Zero Flutter imports.

import 'pricing_calculator.dart';

/// Immutable snapshot of a supplier stock batch for pure-Dart calculations.
class BatchStockSnapshot {
  final String id;
  final int initialGrams;
  final int remainingGrams;
  final int costPerKgCentavos;

  const BatchStockSnapshot({
    required this.id,
    required this.initialGrams,
    required this.remainingGrams,
    required this.costPerKgCentavos,
  });

  int get restoreHeadroomGrams =>
      initialGrams > remainingGrams ? initialGrams - remainingGrams : 0;
}

/// Pure integer calculator for supplier batch weighted-average capital and
/// largest-remainder proportional batch depletion/restoration.
class BatchCostCalculator {
  /// Computes cost per kg in integer centavos from [totalCostCentavos] and [grams],
  /// using integer round-half-up arithmetic.
  static int computeCostPerKgFromTotal({
    required int totalCostCentavos,
    required int grams,
  }) {
    if (totalCostCentavos <= 0) {
      throw ArgumentError.value(
        totalCostCentavos,
        'totalCostCentavos',
        'Total cost must be greater than 0',
      );
    }
    if (grams <= 0) {
      throw ArgumentError.value(grams, 'grams', 'Grams must be greater than 0');
    }

    return ((totalCostCentavos * 1000) + (grams ~/ 2)) ~/ grams;
  }

  /// Computes weighted-average capital per kg (integer centavos, round-half-up)
  /// across all active batches (`remainingGrams > 0`).
  ///
  /// Returns `null` when no batch has positive remaining grams.
  static int? computeWeightedAverageCostPerKg(
    List<BatchStockSnapshot> batches,
  ) {
    int totalRemainingGrams = 0;
    int totalRemainingValueCentavos = 0;

    for (final batch in batches) {
      if (batch.remainingGrams <= 0) continue;
      totalRemainingGrams += batch.remainingGrams;
      totalRemainingValueCentavos += PricingCalculator.computeLineCapital(
        grams: batch.remainingGrams,
        capitalPerKgCentavos: batch.costPerKgCentavos,
      );
    }

    if (totalRemainingGrams <= 0) return null;

    return ((totalRemainingValueCentavos * 1000) +
            (totalRemainingGrams ~/ 2)) ~/
        totalRemainingGrams;
  }

  /// Proportionally allocates [gramsToDeduct] across active batches (`remainingGrams > 0`),
  /// preserving the active batch mix ratio via Largest-Remainder allocation.
  static Map<String, int> allocateBatchDeduction({
    required List<BatchStockSnapshot> batches,
    required int gramsToDeduct,
  }) {
    final entries = batches
        .where((b) => b.remainingGrams > 0)
        .map((b) => _CapacityEntry(b.id, b.remainingGrams))
        .toList();
    return _allocateProportional(entries: entries, targetGrams: gramsToDeduct);
  }

  /// Proportionally allocates [gramsToRestore] back into batch headroom
  /// (`initialGrams - remainingGrams`), capped at available headroom.
  static Map<String, int> allocateBatchRestoration({
    required List<BatchStockSnapshot> batches,
    required int gramsToRestore,
  }) {
    final entries = batches
        .where((b) => b.restoreHeadroomGrams > 0)
        .map((b) => _CapacityEntry(b.id, b.restoreHeadroomGrams))
        .toList();
    return _allocateProportional(entries: entries, targetGrams: gramsToRestore);
  }

  static Map<String, int> _allocateProportional({
    required List<_CapacityEntry> entries,
    required int targetGrams,
  }) {
    if (entries.isEmpty || targetGrams <= 0) return const {};

    final totalCapacity = entries.fold<int>(0, (sum, e) => sum + e.capacity);
    if (totalCapacity <= 0) return const {};

    if (targetGrams >= totalCapacity) {
      return {for (final e in entries) e.id: e.capacity};
    }

    final count = entries.length;
    final allocated = List<int>.filled(count, 0);
    final remainders = List<int>.filled(count, 0);
    int sumAllocated = 0;

    for (int i = 0; i < count; i++) {
      final numerator = targetGrams * entries[i].capacity;
      final base = numerator ~/ totalCapacity;
      allocated[i] = base;
      remainders[i] = numerator % totalCapacity;
      sumAllocated += base;
    }

    final discrepancy = targetGrams - sumAllocated;
    final indices = List<int>.generate(count, (i) => i);
    indices.sort((a, b) {
      final remCmp = remainders[b].compareTo(remainders[a]);
      if (remCmp != 0) return remCmp;
      final capCmp = entries[b].capacity.compareTo(entries[a].capacity);
      if (capCmp != 0) return capCmp;
      return entries[a].id.compareTo(entries[b].id);
    });

    for (int i = 0; i < discrepancy; i++) {
      allocated[indices[i]] += 1;
    }

    return {
      for (int i = 0; i < count; i++)
        if (allocated[i] > 0) entries[i].id: allocated[i],
    };
  }
}

class _CapacityEntry {
  final String id;
  final int capacity;

  const _CapacityEntry(this.id, this.capacity);
}
