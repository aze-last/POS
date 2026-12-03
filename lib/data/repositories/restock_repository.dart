import 'package:drift/drift.dart';

import '../../domain/services/gains_calculator.dart';
import '../../domain/services/pricing_calculator.dart';
import '../database/app_database.dart';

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

  /// Records a purchase of bananas funded by parents.
  Future<int> addRestockPurchase({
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

    return _db
        .into(_db.restockPurchases)
        .insert(
          RestockPurchasesCompanion.insert(
            date: date,
            amountCentavos: amountCentavos,
            note: Value(note),
          ),
        );
  }

  /// Deletes a restock purchase entry by ID.
  /// Throws [StateError] if the purchase belongs to a date whose payout is locked.
  Future<void> deleteRestockPurchase(int id) async {
    final purchase = await (_db.select(
      _db.restockPurchases,
    )..where((r) => r.id.equals(id))).getSingleOrNull();
    if (purchase == null) return;

    final start = DateTime(
      purchase.date.year,
      purchase.date.month,
      purchase.date.day,
    );
    final end = DateTime(
      purchase.date.year,
      purchase.date.month,
      purchase.date.day,
      23,
      59,
      59,
      999,
    );
    final lockedPayout =
        await (_db.select(_db.payouts)..where(
              (p) =>
                  p.date.isBiggerOrEqualValue(start) &
                  p.date.isSmallerOrEqualValue(end) &
                  p.locked.equals(true),
            ))
            .getSingleOrNull();

    if (lockedPayout != null) {
      throw StateError(
        'Cannot delete restock purchase for locked day ${purchase.date}',
      );
    }

    await (_db.delete(
      _db.restockPurchases,
    )..where((r) => r.id.equals(id))).go();
  }

  /// Retrieves all restock purchases, newest first.
  Future<List<RestockPurchase>> getAllRestockPurchases() {
    return (_db.select(_db.restockPurchases)..orderBy([
          (r) => OrderingTerm(expression: r.date, mode: OrderingMode.desc),
          (r) => OrderingTerm(expression: r.id, mode: OrderingMode.desc),
        ]))
        .get();
  }

  /// Streams all restock purchases.
  Stream<List<RestockPurchase>> watchAllRestockPurchases() {
    return (_db.select(_db.restockPurchases)..orderBy([
          (r) => OrderingTerm(expression: r.date, mode: OrderingMode.desc),
          (r) => OrderingTerm(expression: r.id, mode: OrderingMode.desc),
        ]))
        .watch();
  }

  /// Computes the sum of all restock purchases.
  Future<int> getTotalRestockSpendCentavos() async {
    final purchases = await _db.select(_db.restockPurchases).get();
    return purchases.fold<int>(0, (sum, p) => sum + p.amountCentavos);
  }

  /// Computes total returned to parents from locked payouts.
  Future<int> getTotalReturnedToParentsCentavos() async {
    final lockedPayouts = await (_db.select(
      _db.payouts,
    )..where((p) => p.locked.equals(true))).get();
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

    var restockQuery = _db.select(_db.restockPurchases);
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
      ..where((s) => s.voided.equals(false));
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
      )..where((i) => i.saleId.isIn(saleIds))).get();
      for (final item in items) {
        totalCapitalSold += PricingCalculator.computeLineCapital(
          grams: item.grams,
          capitalPerKgCentavos: item.capitalPerKgCentavos,
        );
      }
    }

    var expenseQuery = _db.select(_db.expenses);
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
