import 'dart:convert';

import 'package:drift/drift.dart';

import '../../domain/models/weight.dart';
import '../../domain/services/pricing_calculator.dart';
import '../database/app_database.dart';
import '../database/outbox_writer.dart';
import 'stock_batch_repository.dart';

/// Exception thrown when attempting to edit or void a sale on a locked payout day.
class SaleModificationLockedException implements Exception {
  final String message;
  const SaleModificationLockedException(this.message);

  @override
  String toString() => message;
}

/// Input data for an itemized line when completing or editing a sale.
class SaleLineInput {
  final String productId;
  final String productName;
  final Weight weight;
  final int pricePerKgCentavos;
  final int capitalPerKgCentavos;
  final String? originalItemId;

  const SaleLineInput({
    required this.productId,
    required this.productName,
    required this.weight,
    required this.pricePerKgCentavos,
    required this.capitalPerKgCentavos,
    this.originalItemId,
  });

  int get lineValueCentavos => PricingCalculator.computeLineValue(
    grams: weight.grams,
    pricePerKgCentavos: pricePerKgCentavos,
  );

  int get lineCapitalCentavos => PricingCalculator.computeLineCapital(
    grams: weight.grams,
    capitalPerKgCentavos: capitalPerKgCentavos,
  );
}

/// Result returned after atomically completing or editing a sale.
class CompletedSaleResult {
  final Sale sale;
  final List<SaleItem> items;
  final int discountCentavos;

  const CompletedSaleResult({
    required this.sale,
    required this.items,
    required this.discountCentavos,
  });
}

/// Aggregated sale model including items, calculated capital cost, and net profit.
class SaleWithDetails {
  final Sale sale;
  final List<SaleItem> items;

  const SaleWithDetails({required this.sale, required this.items});

  /// Total capital cost of sold items computed from snapshotted capital per kg.
  int get totalCapitalCentavos => items.fold<int>(
    0,
    (sum, item) =>
        sum +
        PricingCalculator.computeLineCapital(
          grams: item.grams,
          capitalPerKgCentavos: item.capitalPerKgCentavos,
        ),
  );

  /// Discount given on this sale (Exact - Charged).
  int get discountCentavos => sale.exactTotalCentavos > sale.chargedCentavos
      ? sale.exactTotalCentavos - sale.chargedCentavos
      : 0;

  /// Sale margin profit: Charged amount minus snapshotted capital cost.
  int get profitCentavos => sale.chargedCentavos - totalCapitalCentavos;
}

/// Repository responsible for completing, viewing, voiding, and safeguarding sales.
class SaleRepository {
  final AppDatabase _db;

  SaleRepository(this._db);

  DateTime _startOfDay(DateTime d) => DateTime(d.year, d.month, d.day);
  DateTime _endOfDay(DateTime d) =>
      DateTime(d.year, d.month, d.day, 23, 59, 59, 999);

  /// Checks if a given day's payout is locked.
  Future<bool> isDayLocked(DateTime date) async {
    final start = _startOfDay(date);
    final end = _endOfDay(date);

    final lockedPayout =
        await (_db.select(_db.payouts)..where(
              (p) =>
                  p.date.isBiggerOrEqualValue(start) &
                  p.date.isSmallerOrEqualValue(end) &
                  p.locked.equals(true) &
                  p.deletedAt.isNull(),
            ))
            .get();

    return lockedPayout.isNotEmpty;
  }

  /// Reopens a locked day by setting locked = false on its payout.
  Future<void> reopenDay(DateTime date) async {
    final start = _startOfDay(date);
    final end = _endOfDay(date);
    final nowUtc = DateTime.now().toUtc();

    await _db.transaction(() async {
      final targets =
          await (_db.select(_db.payouts)..where(
                (p) =>
                    p.date.isBiggerOrEqualValue(start) &
                    p.date.isSmallerOrEqualValue(end) &
                    p.deletedAt.isNull(),
              ))
              .get();
      if (targets.isEmpty) return;

      await (_db.update(_db.payouts)..where(
            (p) =>
                p.date.isBiggerOrEqualValue(start) &
                p.date.isSmallerOrEqualValue(end) &
                p.deletedAt.isNull(),
          ))
          .write(
            PayoutsCompanion(
              locked: const Value(false),
              updatedAt: Value(nowUtc),
            ),
          );

      final outbox = OutboxWriter(_db);
      for (final target in targets) {
        final updated = await (_db.select(
          _db.payouts,
        )..where((p) => p.id.equals(target.id))).getSingle();
        await outbox.enqueueUpsert(
          entityType: 'payouts',
          entityId: updated.id,
          payload: OutboxWriter.payoutPayload(updated),
          baseUpdatedAt: nowUtc,
        );
      }
    });
  }

  /// Atomically completes a sale in a single database transaction.
  Future<CompletedSaleResult> completeSale({
    required List<SaleLineInput> lines,
    required int chargedCentavos,
    required int paidCentavos,
    DateTime? createdAt,
  }) async {
    if (lines.isEmpty) {
      throw ArgumentError('Cannot complete a sale with zero items');
    }
    if (chargedCentavos <= 0) {
      throw ArgumentError.value(
        chargedCentavos,
        'chargedCentavos',
        'Amount to charge must be greater than 0',
      );
    }
    if (paidCentavos < chargedCentavos) {
      throw ArgumentError.value(
        paidCentavos,
        'paidCentavos',
        'Amount paid must be greater than or equal to amount charged',
      );
    }

    final exactTotal = lines.fold<int>(
      0,
      (sum, line) => sum + line.lineValueCentavos,
    );
    final changeCentavos = paidCentavos - chargedCentavos;
    final discountCentavos = exactTotal > chargedCentavos
        ? exactTotal - chargedCentavos
        : 0;
    final nowUtc = DateTime.now().toUtc();

    return _db.transaction(() async {
      final outbox = OutboxWriter(_db);
      final sale = await _db
          .into(_db.sales)
          .insertReturning(
            SalesCompanion.insert(
              createdAt: createdAt ?? DateTime.now(),
              exactTotalCentavos: exactTotal,
              chargedCentavos: chargedCentavos,
              paidCentavos: paidCentavos,
              changeCentavos: changeCentavos,
              voided: const Value(false),
              updatedAt: Value(nowUtc),
            ),
          );

      await outbox.enqueueUpsert(
        entityType: 'sales',
        entityId: sale.id,
        payload: OutboxWriter.salePayload(sale),
        baseUpdatedAt: nowUtc,
      );

      final insertedItems = <SaleItem>[];
      for (final line in lines) {
        final item = await _db
            .into(_db.saleItems)
            .insertReturning(
              SaleItemsCompanion.insert(
                saleId: sale.id,
                productId: line.productId,
                productNameSnapshot: line.productName,
                grams: line.weight.grams,
                pricePerKgCentavos: line.pricePerKgCentavos,
                capitalPerKgCentavos: line.capitalPerKgCentavos,
                updatedAt: Value(nowUtc),
              ),
            );
        insertedItems.add(item);

        await outbox.enqueueUpsert(
          entityType: 'sale_items',
          entityId: item.id,
          payload: OutboxWriter.saleItemPayload(item),
          baseUpdatedAt: nowUtc,
        );
      }

      final batchRepo = StockBatchRepository(_db);
      final deductedByProduct = <String, int>{};
      for (final line in lines) {
        deductedByProduct.update(
          line.productId,
          (prev) => prev + line.weight.grams,
          ifAbsent: () => line.weight.grams,
        );
      }
      for (final entry in deductedByProduct.entries) {
        await batchRepo.applyProductStockDeltaInTx(entry.key, -entry.value);
      }

      return CompletedSaleResult(
        sale: sale,
        items: insertedItems,
        discountCentavos: discountCentavos,
      );
    });
  }

  /// Voids a sale with audit protection and day-lock verification inside a single transaction.
  Future<void> voidSale(String saleId) async {
    final nowUtc = DateTime.now().toUtc();
    await _db.transaction(() async {
      final outbox = OutboxWriter(_db);
      final sale =
          await (_db.select(_db.sales)
                ..where((s) => s.id.equals(saleId) & s.deletedAt.isNull()))
              .getSingleOrNull();
      if (sale == null) {
        throw ArgumentError('Sale with id $saleId not found');
      }

      if (await isDayLocked(sale.createdAt)) {
        throw const SaleModificationLockedException(
          'This day payout is locked. Reopen the day first to void or edit sales.',
        );
      }

      if (sale.voided) return;

      await (_db.update(_db.sales)..where((s) => s.id.equals(saleId))).write(
        SalesCompanion(voided: const Value(true), updatedAt: Value(nowUtc)),
      );
      final voidedSale = await (_db.select(
        _db.sales,
      )..where((s) => s.id.equals(saleId))).getSingle();
      await outbox.enqueueUpsert(
        entityType: 'sales',
        entityId: voidedSale.id,
        payload: OutboxWriter.salePayload(voidedSale),
        baseUpdatedAt: nowUtc,
      );

      final items = await (_db.select(
        _db.saleItems,
      )..where((i) => i.saleId.equals(saleId) & i.deletedAt.isNull())).get();
      final batchRepo = StockBatchRepository(_db);
      final restoredByProduct = <String, int>{};
      for (final item in items) {
        restoredByProduct.update(
          item.productId,
          (prev) => prev + item.grams,
          ifAbsent: () => item.grams,
        );
      }
      for (final entry in restoredByProduct.entries) {
        await batchRepo.applyProductStockDeltaInTx(entry.key, entry.value);
      }
    });
  }

  /// Edits an existing sale atomically in a single transaction.
  ///
  /// Retains unchanged-line UUIDs when `originalItemId` is provided, soft-deletes
  /// removed lines with `deletedAt` tombstones, inserts new lines with UUIDs,
  /// appends an immutable `sale_edits` row, and enqueues outbox mutations.
  Future<CompletedSaleResult> editSale({
    required String saleId,
    required List<SaleLineInput> newLines,
    required int chargedCentavos,
    required int paidCentavos,
    String? reason,
  }) async {
    return _db.transaction(() async {
      final outbox = OutboxWriter(_db);
      final sale =
          await (_db.select(_db.sales)
                ..where((s) => s.id.equals(saleId) & s.deletedAt.isNull()))
              .getSingleOrNull();
      if (sale == null) {
        throw ArgumentError('Sale with id $saleId not found');
      }

      if (sale.voided) {
        throw StateError('Voided sales cannot be edited');
      }

      if (await isDayLocked(sale.createdAt)) {
        throw const SaleModificationLockedException(
          'This day is paid out. Reopen it first.',
        );
      }

      if (newLines.isEmpty) {
        throw ArgumentError(
          'Cannot edit sale to have 0 lines. Void the sale instead.',
        );
      }

      for (final line in newLines) {
        if (line.weight.grams <= 0) {
          throw ArgumentError('Line grams must be > 0');
        }
        if (line.pricePerKgCentavos <= 0) {
          throw ArgumentError('Line price per kg must be > 0');
        }
      }

      if (chargedCentavos <= 0) {
        throw ArgumentError('Amount charged must be > 0');
      }

      if (paidCentavos < chargedCentavos) {
        throw ArgumentError('Paid amount cannot be less than charged amount');
      }

      final oldItems = await (_db.select(
        _db.saleItems,
      )..where((i) => i.saleId.equals(saleId) & i.deletedAt.isNull())).get();

      final catalogProducts = await _db.select(_db.products).get();
      final productMap = {for (final p in catalogProducts) p.id: p};

      // 1. Capture before_json snapshot
      final oldLineValues = [
        for (final item in oldItems)
          PricingCalculator.computeLineValue(
            grams: item.grams,
            pricePerKgCentavos: item.pricePerKgCentavos,
          ),
      ];
      final oldDiscount = sale.exactTotalCentavos > sale.chargedCentavos
          ? sale.exactTotalCentavos - sale.chargedCentavos
          : 0;
      final oldDiscounts = PricingCalculator.allocateDiscount(
        lineValuesCentavos: oldLineValues,
        totalDiscountCentavos: oldDiscount,
      );

      final beforeMap = {
        'id': sale.id,
        'created_at': sale.createdAt.toIso8601String(),
        'exact_total_centavos': sale.exactTotalCentavos,
        'charged_centavos': sale.chargedCentavos,
        'paid_centavos': sale.paidCentavos,
        'change_centavos': sale.changeCentavos,
        'voided': sale.voided,
        'lines': [
          for (int i = 0; i < oldItems.length; i++)
            {
              'id': oldItems[i].id,
              'product_id': oldItems[i].productId,
              'product_name': oldItems[i].productNameSnapshot,
              'grams': oldItems[i].grams,
              'price_per_kg_centavos': oldItems[i].pricePerKgCentavos,
              'capital_per_kg_centavos': oldItems[i].capitalPerKgCentavos,
              'line_value_centavos': oldLineValues[i],
              'line_discount_centavos': oldDiscounts[i],
            },
        ],
      };

      // 2. Resolve capital for new lines according to invariants
      final effectiveCapitals = <int>[];
      for (final line in newLines) {
        int capital;
        if (line.originalItemId != null) {
          final matchedOld = oldItems
              .where((i) => i.id == line.originalItemId)
              .firstOrNull;
          if (matchedOld != null && matchedOld.productId == line.productId) {
            capital = matchedOld.capitalPerKgCentavos;
          } else {
            capital =
                productMap[line.productId]?.capitalCentavos ??
                line.capitalPerKgCentavos;
          }
        } else {
          final matchedOld = oldItems
              .where((i) => i.productId == line.productId)
              .firstOrNull;
          if (matchedOld != null) {
            capital = matchedOld.capitalPerKgCentavos;
          } else {
            capital =
                productMap[line.productId]?.capitalCentavos ??
                line.capitalPerKgCentavos;
          }
        }
        effectiveCapitals.add(capital);
      }

      // 3. Recompute new exact total, discount allocation, change
      final newLineValues = [
        for (final line in newLines)
          PricingCalculator.computeLineValue(
            grams: line.weight.grams,
            pricePerKgCentavos: line.pricePerKgCentavos,
          ),
      ];
      final exactTotal = newLineValues.fold<int>(0, (sum, v) => sum + v);
      final changeCentavos = paidCentavos - chargedCentavos;
      final totalDiscount = exactTotal > chargedCentavos
          ? exactTotal - chargedCentavos
          : 0;
      final newDiscounts = PricingCalculator.allocateDiscount(
        lineValuesCentavos: newLineValues,
        totalDiscountCentavos: totalDiscount,
      );

      final editedAt = DateTime.now();
      final nowUtc = editedAt.toUtc();

      // 4. Update sales header
      await (_db.update(_db.sales)..where((s) => s.id.equals(saleId))).write(
        SalesCompanion(
          exactTotalCentavos: Value(exactTotal),
          chargedCentavos: Value(chargedCentavos),
          paidCentavos: Value(paidCentavos),
          changeCentavos: Value(changeCentavos),
          editedAt: Value(editedAt),
          editCount: Value(sale.editCount + 1),
          updatedAt: Value(nowUtc),
        ),
      );
      final updatedSale = await (_db.select(
        _db.sales,
      )..where((s) => s.id.equals(saleId))).getSingle();
      await outbox.enqueueUpsert(
        entityType: 'sales',
        entityId: updatedSale.id,
        payload: OutboxWriter.salePayload(updatedSale),
        baseUpdatedAt: nowUtc,
      );

      // 5. Update retained sale_items in place, insert new ones, soft-delete removed ones
      final oldById = {for (final item in oldItems) item.id: item};
      final retainedIds = <String>{};
      final activeItems = <SaleItem>[];

      for (int i = 0; i < newLines.length; i++) {
        final line = newLines[i];
        final origId = line.originalItemId;
        if (origId != null &&
            oldById.containsKey(origId) &&
            !retainedIds.contains(origId)) {
          retainedIds.add(origId);
          await (_db.update(
            _db.saleItems,
          )..where((item) => item.id.equals(origId))).write(
            SaleItemsCompanion(
              productId: Value(line.productId),
              productNameSnapshot: Value(line.productName),
              grams: Value(line.weight.grams),
              pricePerKgCentavos: Value(line.pricePerKgCentavos),
              capitalPerKgCentavos: Value(effectiveCapitals[i]),
              updatedAt: Value(nowUtc),
              deletedAt: const Value(null),
            ),
          );
          final updatedItem = await (_db.select(
            _db.saleItems,
          )..where((item) => item.id.equals(origId))).getSingle();
          activeItems.add(updatedItem);
          await outbox.enqueueUpsert(
            entityType: 'sale_items',
            entityId: updatedItem.id,
            payload: OutboxWriter.saleItemPayload(updatedItem),
            baseUpdatedAt: nowUtc,
          );
        } else {
          final inserted = await _db
              .into(_db.saleItems)
              .insertReturning(
                SaleItemsCompanion.insert(
                  saleId: saleId,
                  productId: line.productId,
                  productNameSnapshot: line.productName,
                  grams: line.weight.grams,
                  pricePerKgCentavos: line.pricePerKgCentavos,
                  capitalPerKgCentavos: effectiveCapitals[i],
                  updatedAt: Value(nowUtc),
                ),
              );
          activeItems.add(inserted);
          await outbox.enqueueUpsert(
            entityType: 'sale_items',
            entityId: inserted.id,
            payload: OutboxWriter.saleItemPayload(inserted),
            baseUpdatedAt: nowUtc,
          );
        }
      }

      for (final oldItem in oldItems) {
        if (!retainedIds.contains(oldItem.id)) {
          await (_db.update(
            _db.saleItems,
          )..where((item) => item.id.equals(oldItem.id))).write(
            SaleItemsCompanion(
              deletedAt: Value(nowUtc),
              updatedAt: Value(nowUtc),
            ),
          );
          final softDeleted = await (_db.select(
            _db.saleItems,
          )..where((item) => item.id.equals(oldItem.id))).getSingle();
          await outbox.enqueueDelete(
            entityType: 'sale_items',
            entityId: softDeleted.id,
            payload: OutboxWriter.saleItemPayload(softDeleted),
            baseUpdatedAt: nowUtc,
          );
        }
      }

      // 6. Record after_json and insert immutable sale_edits audit row
      final afterMap = {
        'id': sale.id,
        'created_at': sale.createdAt.toIso8601String(),
        'exact_total_centavos': exactTotal,
        'charged_centavos': chargedCentavos,
        'paid_centavos': paidCentavos,
        'change_centavos': changeCentavos,
        'voided': sale.voided,
        'lines': [
          for (int i = 0; i < activeItems.length; i++)
            {
              'id': activeItems[i].id,
              'product_id': activeItems[i].productId,
              'product_name': activeItems[i].productNameSnapshot,
              'grams': activeItems[i].grams,
              'price_per_kg_centavos': activeItems[i].pricePerKgCentavos,
              'capital_per_kg_centavos': activeItems[i].capitalPerKgCentavos,
              'line_value_centavos': newLineValues[i],
              'line_discount_centavos': newDiscounts[i],
            },
        ],
      };

      final editRow = await _db
          .into(_db.saleEdits)
          .insertReturning(
            SaleEditsCompanion.insert(
              saleId: saleId,
              editedAt: editedAt,
              beforeJson: jsonEncode(beforeMap),
              afterJson: jsonEncode(afterMap),
              reason: Value(reason),
            ),
          );
      await outbox.enqueueUpsert(
        entityType: 'sale_edits',
        entityId: editRow.id,
        payload: OutboxWriter.saleEditPayload(editRow),
        baseUpdatedAt: nowUtc,
      );

      // 7. Adjust stock batches by per-product net gram delta
      final deltaByProduct = <String, int>{};
      for (final oldItem in oldItems) {
        deltaByProduct.update(
          oldItem.productId,
          (prev) => prev + oldItem.grams,
          ifAbsent: () => oldItem.grams,
        );
      }
      for (final newLine in newLines) {
        deltaByProduct.update(
          newLine.productId,
          (prev) => prev - newLine.weight.grams,
          ifAbsent: () => -newLine.weight.grams,
        );
      }
      final batchRepo = StockBatchRepository(_db);
      for (final entry in deltaByProduct.entries) {
        if (entry.value != 0) {
          await batchRepo.applyProductStockDeltaInTx(entry.key, entry.value);
        }
      }

      return CompletedSaleResult(
        sale: updatedSale,
        items: activeItems,
        discountCentavos: totalDiscount,
      );
    });
  }

  /// Retrieves chronological audit edits for a sale.
  Future<List<SaleEdit>> getSaleEdits(String saleId) {
    return (_db.select(_db.saleEdits)
          ..where((e) => e.saleId.equals(saleId))
          ..orderBy([
            (e) =>
                OrderingTerm(expression: e.editedAt, mode: OrderingMode.desc),
            (e) => OrderingTerm(
              expression: const CustomExpression<int>('rowid'),
              mode: OrderingMode.desc,
            ),
          ]))
        .get();
  }

  /// Streams chronological audit edits for a sale.
  Stream<List<SaleEdit>> watchSaleEdits(String saleId) {
    return (_db.select(_db.saleEdits)
          ..where((e) => e.saleId.equals(saleId))
          ..orderBy([
            (e) =>
                OrderingTerm(expression: e.editedAt, mode: OrderingMode.desc),
            (e) => OrderingTerm(
              expression: const CustomExpression<int>('rowid'),
              mode: OrderingMode.desc,
            ),
          ]))
        .watch();
  }

  /// Counts how many non-voided, non-deleted sales on a day have been edited.
  Future<int> getEditedSalesCountForDay(DateTime date) async {
    final start = _startOfDay(date);
    final end = _endOfDay(date);

    final result =
        await (_db.select(_db.sales)..where(
              (s) =>
                  s.createdAt.isBiggerOrEqualValue(start) &
                  s.createdAt.isSmallerOrEqualValue(end) &
                  s.voided.equals(false) &
                  s.deletedAt.isNull() &
                  s.editCount.isBiggerThanValue(0),
            ))
            .get();

    return result.length;
  }

  /// Retrieves a non-deleted sale by UUID including its non-deleted snapshotted items.
  Future<CompletedSaleResult?> getSaleById(String saleId) async {
    final sale =
        await (_db.select(_db.sales)
              ..where((s) => s.id.equals(saleId) & s.deletedAt.isNull()))
            .getSingleOrNull();
    if (sale == null) return null;

    final items = await (_db.select(
      _db.saleItems,
    )..where((i) => i.saleId.equals(saleId) & i.deletedAt.isNull())).get();
    final discount = sale.exactTotalCentavos > sale.chargedCentavos
        ? sale.exactTotalCentavos - sale.chargedCentavos
        : 0;

    return CompletedSaleResult(
      sale: sale,
      items: items,
      discountCentavos: discount,
    );
  }

  /// Retrieves non-deleted sales with details, optionally filtered by date/range.
  Future<List<SaleWithDetails>> getSalesWithDetails({
    DateTime? dateFilter,
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    var query = _db.select(_db.sales)..where((s) => s.deletedAt.isNull());

    if (dateFilter != null) {
      final start = _startOfDay(dateFilter);
      final end = _endOfDay(dateFilter);
      query = query
        ..where(
          (s) =>
              s.createdAt.isBiggerOrEqualValue(start) &
              s.createdAt.isSmallerOrEqualValue(end),
        );
    } else if (startDate != null && endDate != null) {
      final start = _startOfDay(startDate);
      final end = _endOfDay(endDate);
      query = query
        ..where(
          (s) =>
              s.createdAt.isBiggerOrEqualValue(start) &
              s.createdAt.isSmallerOrEqualValue(end),
        );
    }

    query = query
      ..orderBy([
        (s) => OrderingTerm(expression: s.createdAt, mode: OrderingMode.desc),
      ]);

    final sales = await query.get();
    if (sales.isEmpty) return [];

    final saleIds = sales.map((s) => s.id).toList();
    final allItems = await (_db.select(
      _db.saleItems,
    )..where((i) => i.saleId.isIn(saleIds) & i.deletedAt.isNull())).get();

    final itemsBySaleId = <String, List<SaleItem>>{};
    for (final item in allItems) {
      itemsBySaleId.putIfAbsent(item.saleId, () => []).add(item);
    }

    return sales
        .map((s) => SaleWithDetails(sale: s, items: itemsBySaleId[s.id] ?? []))
        .toList();
  }

  /// Streams non-deleted sales with details for real-time reactivity without N+1 queries.
  Stream<List<SaleWithDetails>> watchSalesWithDetails({
    DateTime? dateFilter,
    DateTime? startDate,
    DateTime? endDate,
  }) {
    var query = _db.select(_db.sales)..where((s) => s.deletedAt.isNull());

    if (dateFilter != null) {
      final start = _startOfDay(dateFilter);
      final end = _endOfDay(dateFilter);
      query = query
        ..where(
          (s) =>
              s.createdAt.isBiggerOrEqualValue(start) &
              s.createdAt.isSmallerOrEqualValue(end),
        );
    } else if (startDate != null && endDate != null) {
      final start = _startOfDay(startDate);
      final end = _endOfDay(endDate);
      query = query
        ..where(
          (s) =>
              s.createdAt.isBiggerOrEqualValue(start) &
              s.createdAt.isSmallerOrEqualValue(end),
        );
    }

    query = query
      ..orderBy([
        (s) => OrderingTerm(expression: s.createdAt, mode: OrderingMode.desc),
      ]);

    return query.watch().asyncMap((sales) async {
      if (sales.isEmpty) return [];
      final saleIds = sales.map((s) => s.id).toList();
      final allItems = await (_db.select(
        _db.saleItems,
      )..where((i) => i.saleId.isIn(saleIds) & i.deletedAt.isNull())).get();

      final itemsBySaleId = <String, List<SaleItem>>{};
      for (final item in allItems) {
        itemsBySaleId.putIfAbsent(item.saleId, () => []).add(item);
      }

      return sales
          .map(
            (s) => SaleWithDetails(sale: s, items: itemsBySaleId[s.id] ?? []),
          )
          .toList();
    });
  }
}
