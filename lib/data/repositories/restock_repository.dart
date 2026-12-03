import 'package:drift/drift.dart';

import '../../domain/services/gains_calculator.dart';
import '../../domain/services/pricing_calculator.dart';
import '../database/app_database.dart';
import '../database/outbox_writer.dart';
import 'stock_batch_repository.dart';

/// Aggregated financial ledger summarizing restock funding and repayments to parents.
class ParentsBalanceLedger {
  final int totalRestockSpendCentavos;
  final int totalReturnedToParentsCentavos;

  const ParentsBalanceLedger({
    required this.totalRestockSpendCentavos,
    required this.totalReturnedToParentsCentavos,
  });

  /// Running balance owed to parents (Restock spend minus returned payouts).
  int get outstandingBalanceCentavos =>
      totalRestockSpendCentavos - totalReturnedToParentsCentavos;
}

/// Repository responsible for tracking restock purchases and running balance with parents.
class RestockRepository {
  final AppDatabase _db;

  RestockRepository(this._db);

  /// Records a purchase of bananas funded by parents and returns its UUID.
  Future<String> addRestockPurchase({
    required DateTime date,
    required int amountCentavos,
    String? note,
  }) async {
    if (amountCentavos <= 0) {
      throw ArgumentError.value(
        amountCentavos,
        'amountCentavos',
        'Amount must be greater than 0',
      );
    }

    final nowUtc = DateTime.now().toUtc();
    return _db.transaction(() async {
      final created = await _db
          .into(_db.restockPurchases)
          .insertReturning(
            RestockPurchasesCompanion.insert(
              date: date,
              amountCentavos: amountCentavos,
              note: Value(note),
              updatedAt: Value(nowUtc),
            ),
          );

      await OutboxWriter(_db).enqueueUpsert(
        entityType: 'restock_purchases',
        entityId: created.id,
        payload: OutboxWriter.restockPayload(created),
        baseUpdatedAt: nowUtc,
      );

      return created.id;
    });
  }

  Future<void> _assertDayUnlocked(DateTime date, String action) async {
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
      throw StateError('Cannot $action restock purchase for locked day $date');
    }
  }

  /// Updates an existing restock purchase entry's amount and note.
  /// Throws [StateError] if the purchase belongs to a date whose payout is locked.
  Future<void> updateRestockPurchase({
    required String id,
    required int amountCentavos,
    String? note,
  }) async {
    if (amountCentavos <= 0) {
      throw ArgumentError.value(
        amountCentavos,
        'amountCentavos',
        'Amount must be greater than 0',
      );
    }

    final purchase = await (_db.select(
      _db.restockPurchases,
    )..where((r) => r.id.equals(id) & r.deletedAt.isNull())).getSingleOrNull();
    if (purchase == null) {
      throw ArgumentError('Restock purchase with id $id not found');
    }

    await _assertDayUnlocked(purchase.date, 'edit');

    final cleanNote = note?.trim();
    final nowUtc = DateTime.now().toUtc();
    await _db.transaction(() async {
      await (_db.update(
        _db.restockPurchases,
      )..where((r) => r.id.equals(id))).write(
        RestockPurchasesCompanion(
          amountCentavos: Value(amountCentavos),
          note: Value(
            cleanNote != null && cleanNote.isNotEmpty ? cleanNote : null,
          ),
          updatedAt: Value(nowUtc),
        ),
      );
      final updated = (await (_db.select(
        _db.restockPurchases,
      )..where((r) => r.id.equals(id))).getSingle());
      await OutboxWriter(_db).enqueueUpsert(
        entityType: 'restock_purchases',
        entityId: updated.id,
        payload: OutboxWriter.restockPayload(updated),
        baseUpdatedAt: nowUtc,
      );
    });
  }

  /// Soft-deletes a restock purchase entry and linked batches by UUID.
  /// Throws [StateError] if the purchase belongs to a date whose payout is locked.
  Future<void> deleteRestockPurchase(String id) async {
    final purchase = await (_db.select(
      _db.restockPurchases,
    )..where((r) => r.id.equals(id) & r.deletedAt.isNull())).getSingleOrNull();
    if (purchase == null) return;

    await _assertDayUnlocked(purchase.date, 'delete');

    final nowUtc = DateTime.now().toUtc();
    await _db.transaction(() async {
      final outbox = OutboxWriter(_db);
      final linkedBatches =
          await (_db.select(_db.stockBatches)..where(
                (b) => b.restockPurchaseId.equals(id) & b.deletedAt.isNull(),
              ))
              .get();

      if (linkedBatches.isNotEmpty) {
        await (_db.update(
          _db.stockBatches,
        )..where((b) => b.restockPurchaseId.equals(id))).write(
          StockBatchesCompanion(
            deletedAt: Value(nowUtc),
            updatedAt: Value(nowUtc),
          ),
        );
        final deletedBatches = await (_db.select(
          _db.stockBatches,
        )..where((b) => b.restockPurchaseId.equals(id))).get();
        for (final batch in deletedBatches) {
          await outbox.enqueueDelete(
            entityType: 'stock_batches',
            entityId: batch.id,
            payload: OutboxWriter.stockBatchPayload(batch),
            baseUpdatedAt: nowUtc,
          );
        }
      }

      await (_db.update(
        _db.restockPurchases,
      )..where((r) => r.id.equals(id))).write(
        RestockPurchasesCompanion(
          deletedAt: Value(nowUtc),
          updatedAt: Value(nowUtc),
        ),
      );
      final deletedPurchase = await (_db.select(
        _db.restockPurchases,
      )..where((r) => r.id.equals(id))).getSingleOrNull();
      if (deletedPurchase != null) {
        await outbox.enqueueDelete(
          entityType: 'restock_purchases',
          entityId: deletedPurchase.id,
          payload: OutboxWriter.restockPayload(deletedPurchase),
          baseUpdatedAt: nowUtc,
        );
      }

      if (linkedBatches.isNotEmpty) {
        final batchRepo = StockBatchRepository(_db);
        for (final productId in linkedBatches.map((b) => b.productId).toSet()) {
          await batchRepo.recomputeProductCapitalInTx(productId);
        }
      }
    });
  }

  /// Retrieves all non-deleted restock purchases, newest first.
  Future<List<RestockPurchase>> getAllRestockPurchases() {
    return (_db.select(_db.restockPurchases)
          ..where((r) => r.deletedAt.isNull())
          ..orderBy([
            (r) => OrderingTerm(expression: r.date, mode: OrderingMode.desc),
            (r) => OrderingTerm(
              expression: const CustomExpression<int>('rowid'),
              mode: OrderingMode.desc,
            ),
          ]))
        .get();
  }

  /// Streams all non-deleted restock purchases.
  Stream<List<RestockPurchase>> watchAllRestockPurchases() {
    return (_db.select(_db.restockPurchases)
          ..where((r) => r.deletedAt.isNull())
          ..orderBy([
            (r) => OrderingTerm(expression: r.date, mode: OrderingMode.desc),
            (r) => OrderingTerm(
              expression: const CustomExpression<int>('rowid'),
              mode: OrderingMode.desc,
            ),
          ]))
        .watch();
  }

  /// Computes the sum of all non-deleted restock purchases.
  Future<int> getTotalRestockSpendCentavos() async {
    final purchases = await (_db.select(
      _db.restockPurchases,
    )..where((r) => r.deletedAt.isNull())).get();
    return purchases.fold<int>(0, (sum, p) => sum + p.amountCentavos);
  }

  /// Computes total returned to parents from locked payouts.
  Future<int> getTotalReturnedToParentsCentavos() async {
    final lockedPayouts = await (_db.select(
      _db.payouts,
    )..where((p) => p.locked.equals(true) & p.deletedAt.isNull())).get();
    return lockedPayouts.fold<int>(0, (sum, p) => sum + p.toParentsCentavos);
  }

  /// Retrieves the running parents balance ledger.
  Future<ParentsBalanceLedger> getParentsBalanceLedger() async {
    final restock = await getTotalRestockSpendCentavos();
    final returned = await getTotalReturnedToParentsCentavos();

    return ParentsBalanceLedger(
      totalRestockSpendCentavos: restock,
      totalReturnedToParentsCentavos: returned,
    );
  }

  /// Streams the running parents balance ledger reactively.
  Stream<ParentsBalanceLedger> watchParentsBalanceLedger() async* {
    yield await getParentsBalanceLedger();
    await for (final _ in _db.tableUpdates(
      TableUpdateQuery.onAllTables([_db.restockPurchases, _db.payouts]),
    )) {
      yield await getParentsBalanceLedger();
    }
  }

  /// Computes Restock Capital Recovery summary (all-time, or bounded by [startDate]..[endDate]).
  ///
  /// Excludes voided sales and uses snapshotted capital per kg on sale items.
  Future<RestockRecoverySummary> getRestockRecoverySummary({
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    final DateTime? start = startDate != null
        ? DateTime(startDate.year, startDate.month, startDate.day)
        : null;
    final DateTime? end = endDate != null
        ? DateTime(endDate.year, endDate.month, endDate.day, 23, 59, 59, 999)
        : null;

    var restockQuery = _db.select(_db.restockPurchases)
      ..where((r) => r.deletedAt.isNull());
    if (start != null && end != null) {
      restockQuery = restockQuery
        ..where(
          (r) =>
              r.date.isBiggerOrEqualValue(start) &
              r.date.isSmallerOrEqualValue(end),
        );
    }
    final purchases = await restockQuery.get();
    final totalRestock = purchases.fold<int>(
      0,
      (sum, p) => sum + p.amountCentavos,
    );

    var salesQuery = _db.select(_db.sales)
      ..where((s) => s.voided.equals(false) & s.deletedAt.isNull());
    if (start != null && end != null) {
      salesQuery = salesQuery
        ..where(
          (s) =>
              s.createdAt.isBiggerOrEqualValue(start) &
              s.createdAt.isSmallerOrEqualValue(end),
        );
    }
    final activeSales = await salesQuery.get();
    final totalSales = activeSales.fold<int>(
      0,
      (sum, s) => sum + s.chargedCentavos,
    );

    int totalCapitalSold = 0;
    if (activeSales.isNotEmpty) {
      final saleIds = activeSales.map((s) => s.id).toList();
      final items = await (_db.select(
        _db.saleItems,
      )..where((i) => i.saleId.isIn(saleIds) & i.deletedAt.isNull())).get();
      for (final item in items) {
        totalCapitalSold += PricingCalculator.computeLineCapital(
          grams: item.grams,
          capitalPerKgCentavos: item.capitalPerKgCentavos,
        );
      }
    }

    var expenseQuery = _db.select(_db.expenses)
      ..where((e) => e.deletedAt.isNull());
    if (start != null && end != null) {
      expenseQuery = expenseQuery
        ..where(
          (e) =>
              e.date.isBiggerOrEqualValue(start) &
              e.date.isSmallerOrEqualValue(end),
        );
    }
    final expenses = await expenseQuery.get();
    int totalSpoilage = 0;
    int totalOtherExpenses = 0;
    for (final exp in expenses) {
      if (exp.type == 'spoilage') {
        totalSpoilage += exp.amountCentavos;
      } else {
        totalOtherExpenses += exp.amountCentavos;
      }
    }

    return GainsCalculator.calculateRestockRecovery(
      restockCapitalCentavos: totalRestock,
      salesCentavos: totalSales,
      capitalSoldCentavos: totalCapitalSold,
      spoilageCentavos: totalSpoilage,
      otherExpensesCentavos: totalOtherExpenses,
    );
  }

  /// Streams Restock Capital Recovery summary reactively across sales, items, expenses, and restocks.
  Stream<RestockRecoverySummary> watchRestockRecoverySummary({
    DateTime? startDate,
    DateTime? endDate,
  }) async* {
    yield await getRestockRecoverySummary(
      startDate: startDate,
      endDate: endDate,
    );
    await for (final _ in _db.tableUpdates(
      TableUpdateQuery.onAllTables([
        _db.restockPurchases,
        _db.sales,
        _db.saleItems,
        _db.expenses,
      ]),
    )) {
      yield await getRestockRecoverySummary(
        startDate: startDate,
        endDate: endDate,
      );
    }
  }
}
