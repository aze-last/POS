import 'package:drift/drift.dart';

import '../../domain/services/batch_cost_calculator.dart';
import '../../domain/services/pricing_calculator.dart';
import '../../domain/utils/formatters.dart';
import '../database/app_database.dart';
import '../database/outbox_writer.dart';

/// Per-product active batch stock summary.
class ProductBatchSummary {
  final String productId;
  final int totalRemainingGrams;
  final int activeBatchCount;

  const ProductBatchSummary({
    required this.productId,
    required this.totalRemainingGrams,
    required this.activeBatchCount,
  });
}

/// Repository managing supplier stock batches, automatic restock linkage,
/// weighted-average capital updates, and proportional batch depletion/restoration.
class StockBatchRepository {
  final AppDatabase _db;

  StockBatchRepository(this._db);

  /// Records a new supplier stock batch for [productId].
  Future<StockBatche> addBatch({
    required String productId,
    required DateTime date,
    required int initialGrams,
    int? costPerKgCentavos,
    int? totalCostCentavos,
    String? supplierNote,
    bool recordAsRestock = true,
  }) async {
    final resolved = _resolveCostsAndNote(
      initialGrams: initialGrams,
      costPerKgCentavos: costPerKgCentavos,
      totalCostCentavos: totalCostCentavos,
      supplierNote: supplierNote,
    );
    final nowUtc = DateTime.now().toUtc();

    return _db.transaction(() async {
      final outbox = OutboxWriter(_db);
      final product =
          await (_db.select(_db.products)
                ..where((p) => p.id.equals(productId) & p.deletedAt.isNull()))
              .getSingleOrNull();
      if (product == null) {
        throw ArgumentError('Product with id $productId not found');
      }

      String? restockPurchaseId;
      if (recordAsRestock) {
        final restockNote = _formatLinkedRestockNote(
          productName: product.name,
          grams: initialGrams,
          costPerKgCentavos: resolved.costPerKgCentavos,
          supplierNote: resolved.effectiveNote,
        );
        final restock = await _db
            .into(_db.restockPurchases)
            .insertReturning(
              RestockPurchasesCompanion.insert(
                date: date,
                amountCentavos: resolved.totalCostCentavos,
                note: Value(restockNote),
                updatedAt: Value(nowUtc),
              ),
            );
        restockPurchaseId = restock.id;
        await outbox.enqueueUpsert(
          entityType: 'restock_purchases',
          entityId: restock.id,
          payload: OutboxWriter.restockPayload(restock),
          baseUpdatedAt: nowUtc,
        );
      }

      final batch = await _db
          .into(_db.stockBatches)
          .insertReturning(
            StockBatchesCompanion.insert(
              productId: productId,
              date: date,
              initialGrams: initialGrams,
              remainingGrams: initialGrams,
              costPerKgCentavos: resolved.costPerKgCentavos,
              totalCostCentavos: resolved.totalCostCentavos,
              supplierNote: Value(resolved.effectiveNote),
              restockPurchaseId: Value(restockPurchaseId),
              updatedAt: Value(nowUtc),
            ),
          );

      await outbox.enqueueUpsert(
        entityType: 'stock_batches',
        entityId: batch.id,
        payload: OutboxWriter.stockBatchPayload(batch),
        baseUpdatedAt: nowUtc,
      );

      await recomputeProductCapitalInTx(productId);

      return batch;
    });
  }

  /// Edits an existing supplier stock batch in one transaction, adjusting
  /// [remainingGrams] by the change in [initialGrams] (clamped >= 0), syncing
  /// the linked `restock_purchases` entry, and recomputing weighted-average capital.
  Future<StockBatche> updateBatch({
    required String id,
    required int initialGrams,
    int? costPerKgCentavos,
    int? totalCostCentavos,
    String? supplierNote,
  }) async {
    final resolved = _resolveCostsAndNote(
      initialGrams: initialGrams,
      costPerKgCentavos: costPerKgCentavos,
      totalCostCentavos: totalCostCentavos,
      supplierNote: supplierNote,
    );

    final existing = await (_db.select(
      _db.stockBatches,
    )..where((b) => b.id.equals(id) & b.deletedAt.isNull())).getSingleOrNull();
    if (existing == null) {
      throw ArgumentError('Stock batch with id $id not found');
    }

    await _assertDayUnlocked(existing.date);

    return _db.transaction(() async {
      final outbox = OutboxWriter(_db);
      final product = await (_db.select(
        _db.products,
      )..where((p) => p.id.equals(existing.productId))).getSingle();

      final consumedGrams = existing.initialGrams > existing.remainingGrams
          ? existing.initialGrams - existing.remainingGrams
          : 0;
      final nextRemaining = initialGrams > consumedGrams
          ? initialGrams - consumedGrams
          : 0;
      final nowUtc = DateTime.now().toUtc();

      await (_db.update(_db.stockBatches)..where((b) => b.id.equals(id))).write(
        StockBatchesCompanion(
          initialGrams: Value(initialGrams),
          remainingGrams: Value(nextRemaining),
          costPerKgCentavos: Value(resolved.costPerKgCentavos),
          totalCostCentavos: Value(resolved.totalCostCentavos),
          supplierNote: Value(resolved.effectiveNote),
          updatedAt: Value(nowUtc),
        ),
      );
      final updatedBatch = await (_db.select(
        _db.stockBatches,
      )..where((b) => b.id.equals(id))).getSingle();
      await outbox.enqueueUpsert(
        entityType: 'stock_batches',
        entityId: updatedBatch.id,
        payload: OutboxWriter.stockBatchPayload(updatedBatch),
        baseUpdatedAt: nowUtc,
      );

      if (existing.restockPurchaseId != null) {
        final restockNote = _formatLinkedRestockNote(
          productName: product.name,
          grams: initialGrams,
          costPerKgCentavos: resolved.costPerKgCentavos,
          supplierNote: resolved.effectiveNote,
        );
        await (_db.update(
          _db.restockPurchases,
        )..where((r) => r.id.equals(existing.restockPurchaseId!))).write(
          RestockPurchasesCompanion(
            amountCentavos: Value(resolved.totalCostCentavos),
            note: Value(restockNote),
            updatedAt: Value(nowUtc),
          ),
        );
        final updatedRestock =
            await (_db.select(_db.restockPurchases)
                  ..where((r) => r.id.equals(existing.restockPurchaseId!)))
                .getSingleOrNull();
        if (updatedRestock != null) {
          await outbox.enqueueUpsert(
            entityType: 'restock_purchases',
            entityId: updatedRestock.id,
            payload: OutboxWriter.restockPayload(updatedRestock),
            baseUpdatedAt: nowUtc,
          );
        }
      }

      await recomputeProductCapitalInTx(existing.productId);

      return updatedBatch;
    });
  }

  /// Looks up the non-deleted stock batch linked to [restockPurchaseId], if any.
  Future<StockBatche?> getBatchByRestockPurchaseId(String restockPurchaseId) {
    return (_db.select(_db.stockBatches)..where(
          (b) =>
              b.restockPurchaseId.equals(restockPurchaseId) &
              b.deletedAt.isNull(),
        ))
        .getSingleOrNull();
  }

  _ResolvedBatchCosts _resolveCostsAndNote({
    required int initialGrams,
    int? costPerKgCentavos,
    int? totalCostCentavos,
    String? supplierNote,
  }) {
    if (initialGrams <= 0) {
      throw ArgumentError.value(
        initialGrams,
        'initialGrams',
        'Batch weight must be greater than 0',
      );
    }
    if (costPerKgCentavos == null && totalCostCentavos == null) {
      throw ArgumentError(
        'Either costPerKgCentavos or totalCostCentavos must be provided',
      );
    }

    final int resolvedCostPerKg;
    final int resolvedTotalCost;

    if (costPerKgCentavos != null) {
      if (costPerKgCentavos <= 0) {
        throw ArgumentError.value(
          costPerKgCentavos,
          'costPerKgCentavos',
          'Cost per kg must be greater than 0',
        );
      }
      resolvedCostPerKg = costPerKgCentavos;
      resolvedTotalCost =
          totalCostCentavos ??
          PricingCalculator.computeLineCapital(
            grams: initialGrams,
            capitalPerKgCentavos: resolvedCostPerKg,
          );
    } else {
      if (totalCostCentavos! <= 0) {
        throw ArgumentError.value(
          totalCostCentavos,
          'totalCostCentavos',
          'Total cost must be greater than 0',
        );
      }
      resolvedTotalCost = totalCostCentavos;
      resolvedCostPerKg = BatchCostCalculator.computeCostPerKgFromTotal(
        totalCostCentavos: resolvedTotalCost,
        grams: initialGrams,
      );
    }

    final cleanNote = supplierNote?.trim();
    final effectiveNote = (cleanNote != null && cleanNote.isNotEmpty)
        ? cleanNote
        : null;

    return _ResolvedBatchCosts(
      costPerKgCentavos: resolvedCostPerKg,
      totalCostCentavos: resolvedTotalCost,
      effectiveNote: effectiveNote,
    );
  }

  String _formatLinkedRestockNote({
    required String productName,
    required int grams,
    required int costPerKgCentavos,
    required String? supplierNote,
  }) {
    return '$productName ${formatWeight(grams)} @ ${formatMoney(costPerKgCentavos)}/kg'
        '${supplierNote != null ? ' · $supplierNote' : ''}';
  }

  /// Soft-deletes a supplier stock batch and its linked restock purchase (if any),
  /// blocking if the batch's calendar day payout is locked.
  Future<void> deleteBatch(String id) async {
    final batch = await (_db.select(
      _db.stockBatches,
    )..where((b) => b.id.equals(id) & b.deletedAt.isNull())).getSingleOrNull();
    if (batch == null) return;

    await _assertDayUnlocked(batch.date);

    final nowUtc = DateTime.now().toUtc();
    await _db.transaction(() async {
      final outbox = OutboxWriter(_db);
      await (_db.update(_db.stockBatches)..where((b) => b.id.equals(id))).write(
        StockBatchesCompanion(
          deletedAt: Value(nowUtc),
          updatedAt: Value(nowUtc),
        ),
      );
      final deletedBatch = await (_db.select(
        _db.stockBatches,
      )..where((b) => b.id.equals(id))).getSingleOrNull();
      if (deletedBatch != null) {
        await outbox.enqueueDelete(
          entityType: 'stock_batches',
          entityId: deletedBatch.id,
          payload: OutboxWriter.stockBatchPayload(deletedBatch),
          baseUpdatedAt: nowUtc,
        );
      }

      if (batch.restockPurchaseId != null) {
        await (_db.update(
          _db.restockPurchases,
        )..where((r) => r.id.equals(batch.restockPurchaseId!))).write(
          RestockPurchasesCompanion(
            deletedAt: Value(nowUtc),
            updatedAt: Value(nowUtc),
          ),
        );
        final deletedRestock =
            await (_db.select(_db.restockPurchases)
                  ..where((r) => r.id.equals(batch.restockPurchaseId!)))
                .getSingleOrNull();
        if (deletedRestock != null) {
          await outbox.enqueueDelete(
            entityType: 'restock_purchases',
            entityId: deletedRestock.id,
            payload: OutboxWriter.restockPayload(deletedRestock),
            baseUpdatedAt: nowUtc,
          );
        }
      }
      await recomputeProductCapitalInTx(batch.productId);
    });
  }

  /// Applies a signed weight delta (negative = deduct, positive = restore)
  /// proportionally across [productId]'s batches inside the active transaction,
  /// then recomputes the variety's weighted-average capital.
  Future<void> applyProductStockDeltaInTx(
    String productId,
    int deltaGrams,
  ) async {
    if (deltaGrams == 0) return;

    final rows =
        await (_db.select(_db.stockBatches)..where(
              (b) => b.productId.equals(productId) & b.deletedAt.isNull(),
            ))
            .get();
    if (rows.isEmpty) return;

    final snapshots = rows
        .map(
          (r) => BatchStockSnapshot(
            id: r.id,
            initialGrams: r.initialGrams,
            remainingGrams: r.remainingGrams,
            costPerKgCentavos: r.costPerKgCentavos,
          ),
        )
        .toList();

    final Map<String, int> changes;
    final bool isDeduct = deltaGrams < 0;
    if (isDeduct) {
      changes = BatchCostCalculator.allocateBatchDeduction(
        batches: snapshots,
        gramsToDeduct: -deltaGrams,
      );
    } else {
      changes = BatchCostCalculator.allocateBatchRestoration(
        batches: snapshots,
        gramsToRestore: deltaGrams,
      );
    }

    if (changes.isEmpty) return;

    final nowUtc = DateTime.now().toUtc();
    final byId = {for (final r in rows) r.id: r};
    final outbox = OutboxWriter(_db);

    for (final entry in changes.entries) {
      final row = byId[entry.key];
      if (row == null) continue;
      final nextRemaining = isDeduct
          ? row.remainingGrams - entry.value
          : row.remainingGrams + entry.value;

      await (_db.update(
        _db.stockBatches,
      )..where((b) => b.id.equals(row.id))).write(
        StockBatchesCompanion(
          remainingGrams: Value(nextRemaining),
          updatedAt: Value(nowUtc),
        ),
      );
      final updated = await (_db.select(
        _db.stockBatches,
      )..where((b) => b.id.equals(row.id))).getSingle();
      await outbox.enqueueUpsert(
        entityType: 'stock_batches',
        entityId: updated.id,
        payload: OutboxWriter.stockBatchPayload(updated),
        baseUpdatedAt: nowUtc,
      );
    }

    await recomputeProductCapitalInTx(productId);
  }

  /// Recomputes [productId]'s weighted-average capital from active batches
  /// (`remainingGrams > 0`) inside the active transaction.
  Future<void> recomputeProductCapitalInTx(String productId) async {
    final rows =
        await (_db.select(_db.stockBatches)..where(
              (b) =>
                  b.productId.equals(productId) &
                  b.deletedAt.isNull() &
                  b.remainingGrams.isBiggerThanValue(0),
            ))
            .get();

    final snapshots = rows
        .map(
          (r) => BatchStockSnapshot(
            id: r.id,
            initialGrams: r.initialGrams,
            remainingGrams: r.remainingGrams,
            costPerKgCentavos: r.costPerKgCentavos,
          ),
        )
        .toList();

    final newAvg = BatchCostCalculator.computeWeightedAverageCostPerKg(
      snapshots,
    );
    if (newAvg == null) return;

    final product = await (_db.select(
      _db.products,
    )..where((p) => p.id.equals(productId))).getSingleOrNull();
    if (product == null || product.capitalCentavos == newAvg) return;

    final nowUtc = DateTime.now().toUtc();
    final outbox = OutboxWriter(_db);

    final history = await _db
        .into(_db.capitalHistory)
        .insertReturning(
          CapitalHistoryCompanion.insert(
            productId: productId,
            oldCentavos: product.capitalCentavos,
            newCentavos: newAvg,
            changedAt: DateTime.now(),
            updatedAt: Value(nowUtc),
          ),
        );
    await outbox.enqueueUpsert(
      entityType: 'capital_history',
      entityId: history.id,
      payload: OutboxWriter.capitalHistoryPayload(history),
      baseUpdatedAt: nowUtc,
    );

    await (_db.update(
      _db.products,
    )..where((p) => p.id.equals(productId))).write(
      ProductsCompanion(
        capitalCentavos: Value(newAvg),
        updatedAt: Value(nowUtc),
      ),
    );
    final updatedProduct = await (_db.select(
      _db.products,
    )..where((p) => p.id.equals(productId))).getSingle();
    await outbox.enqueueUpsert(
      entityType: 'products',
      entityId: updatedProduct.id,
      payload: OutboxWriter.productPayload(updatedProduct),
      baseUpdatedAt: nowUtc,
    );
  }

  Future<void> _assertDayUnlocked(DateTime date) async {
    final start = DateTime(date.year, date.month, date.day);
    final end = DateTime(date.year, date.month, date.day, 23, 59, 59, 999);
    final lockedPayout =
        await (_db.select(_db.payouts)..where(
              (p) =>
                  p.date.isBiggerOrEqualValue(start) &
                  p.date.isSmallerOrEqualValue(end) &
                  p.locked.equals(true) &
                  p.deletedAt.isNull(),
            ))
            .getSingleOrNull();
    if (lockedPayout != null) {
      throw StateError('Cannot delete stock batch for locked day $date');
    }
  }

  /// Retrieves all non-deleted batches for [productId], newest first.
  Future<List<StockBatche>> getBatchesForProduct(String productId) {
    return (_db.select(_db.stockBatches)
          ..where((b) => b.productId.equals(productId) & b.deletedAt.isNull())
          ..orderBy([
            (b) => OrderingTerm(expression: b.date, mode: OrderingMode.desc),
            (b) => OrderingTerm(
              expression: const CustomExpression<int>('rowid'),
              mode: OrderingMode.desc,
            ),
          ]))
        .get();
  }

  /// Streams all non-deleted batches for [productId], newest first.
  Stream<List<StockBatche>> watchBatchesForProduct(String productId) {
    return (_db.select(_db.stockBatches)
          ..where((b) => b.productId.equals(productId) & b.deletedAt.isNull())
          ..orderBy([
            (b) => OrderingTerm(expression: b.date, mode: OrderingMode.desc),
            (b) => OrderingTerm(
              expression: const CustomExpression<int>('rowid'),
              mode: OrderingMode.desc,
            ),
          ]))
        .watch();
  }

  /// Streams per-product active stock totals across all varieties.
  Stream<Map<String, ProductBatchSummary>> watchActiveStockByProduct() {
    return (_db.select(_db.stockBatches)..where(
          (b) => b.deletedAt.isNull() & b.remainingGrams.isBiggerThanValue(0),
        ))
        .watch()
        .map((rows) {
          final gramsMap = <String, int>{};
          final countMap = <String, int>{};
          for (final r in rows) {
            gramsMap.update(
              r.productId,
              (prev) => prev + r.remainingGrams,
              ifAbsent: () => r.remainingGrams,
            );
            countMap.update(r.productId, (prev) => prev + 1, ifAbsent: () => 1);
          }
          return {
            for (final productId in gramsMap.keys)
              productId: ProductBatchSummary(
                productId: productId,
                totalRemainingGrams: gramsMap[productId]!,
                activeBatchCount: countMap[productId]!,
              ),
          };
        });
  }
}

class _ResolvedBatchCosts {
  final int costPerKgCentavos;
  final int totalCostCentavos;
  final String? effectiveNote;

  const _ResolvedBatchCosts({
    required this.costPerKgCentavos,
    required this.totalCostCentavos,
    required this.effectiveNote,
  });
}
