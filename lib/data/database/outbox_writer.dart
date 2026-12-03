import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import 'app_database.dart';

/// Writes transactional outbox entries inside the caller's Drift DB transaction.
///
/// Mutable entity mutations coalesce into an existing `'pending'` outbox row
/// for the same `(entityType, entityId)` while preserving a fresh
/// `clientMutationId` for idempotent server retries. Immutable append-only
/// entities (`sale_edits`, `capital_history`) always insert distinct rows.
class OutboxWriter {
  static const _uuid = Uuid();
  static const Set<String> _appendOnlyEntities = {
    'sale_edits',
    'capital_history',
  };

  /// Dependency order rank for topological batch pushes (parents before children).
  static const Map<String, int> entityOrderRank = {
    'products': 1,
    'restock_purchases': 2,
    'stock_batches': 3,
    'capital_history': 4,
    'sales': 5,
    'sale_items': 6,
    'sale_edits': 7,
    'expenses': 8,
    'payouts': 9,
    'settings': 10,
  };

  final AppDatabase _db;

  const OutboxWriter(this._db);

  Future<void> enqueueUpsert({
    required String entityType,
    required String entityId,
    required Map<String, dynamic> payload,
    DateTime? baseUpdatedAt,
  }) {
    return _enqueue(
      entityType: entityType,
      entityId: entityId,
      op: 'upsert',
      payload: payload,
      baseUpdatedAt: baseUpdatedAt,
    );
  }

  Future<void> enqueueDelete({
    required String entityType,
    required String entityId,
    required Map<String, dynamic> payload,
    DateTime? baseUpdatedAt,
  }) {
    return _enqueue(
      entityType: entityType,
      entityId: entityId,
      op: 'delete',
      payload: payload,
      baseUpdatedAt: baseUpdatedAt,
    );
  }

  Future<void> _enqueue({
    required String entityType,
    required String entityId,
    required String op,
    required Map<String, dynamic> payload,
    DateTime? baseUpdatedAt,
  }) async {
    final nowUtc = DateTime.now().toUtc();
    final encoded = jsonEncode(payload);
    final mutationId = _uuid.v4();

    if (!_appendOnlyEntities.contains(entityType)) {
      final existing =
          await (_db.select(_db.outboxItems)..where(
                (o) =>
                    o.entityType.equals(entityType) &
                    o.entityId.equals(entityId) &
                    o.status.equals('pending'),
              ))
              .getSingleOrNull();

      if (existing != null) {
        await (_db.update(
          _db.outboxItems,
        )..where((o) => o.id.equals(existing.id))).write(
          OutboxItemsCompanion(
            clientMutationId: Value(mutationId),
            op: Value(op),
            payloadJson: Value(encoded),
            baseUpdatedAt: Value(existing.baseUpdatedAt ?? baseUpdatedAt),
            nextRetryAt: const Value(null),
            lastError: const Value(null),
          ),
        );
        return;
      }
    }

    await _db
        .into(_db.outboxItems)
        .insert(
          OutboxItemsCompanion.insert(
            id: Value(_uuid.v4()),
            clientMutationId: Value(mutationId),
            entityType: entityType,
            entityId: entityId,
            op: op,
            payloadJson: encoded,
            baseUpdatedAt: Value(baseUpdatedAt),
            createdAt: nowUtc,
          ),
        );
  }

  static Map<String, dynamic> productPayload(Product p) => {
    'id': p.id,
    'name': p.name,
    'default_price_centavos': p.defaultPriceCentavos,
    'capital_centavos': p.capitalCentavos,
    'sort_order': p.sortOrder,
    'archived': p.archived,
    'image_hash': p.imageHash,
    'updated_at': (p.updatedAt ?? DateTime.now().toUtc())
        .toUtc()
        .toIso8601String(),
    'deleted_at': p.deletedAt?.toUtc().toIso8601String(),
  };

  static Map<String, dynamic> capitalHistoryPayload(CapitalHistoryData c) => {
    'id': c.id,
    'product_id': c.productId,
    'old_centavos': c.oldCentavos,
    'new_centavos': c.newCentavos,
    'changed_at': c.changedAt.toUtc().toIso8601String(),
    'updated_at': (c.updatedAt ?? c.changedAt).toUtc().toIso8601String(),
  };

  static Map<String, dynamic> restockPayload(RestockPurchase r) => {
    'id': r.id,
    'date': r.date.toUtc().toIso8601String(),
    'amount_centavos': r.amountCentavos,
    'note': r.note,
    'updated_at': (r.updatedAt ?? DateTime.now().toUtc())
        .toUtc()
        .toIso8601String(),
    'deleted_at': r.deletedAt?.toUtc().toIso8601String(),
  };

  static Map<String, dynamic> stockBatchPayload(StockBatche b) => {
    'id': b.id,
    'product_id': b.productId,
    'date': b.date.toUtc().toIso8601String(),
    'initial_grams': b.initialGrams,
    'remaining_grams': b.remainingGrams,
    'cost_per_kg_centavos': b.costPerKgCentavos,
    'total_cost_centavos': b.totalCostCentavos,
    'supplier_note': b.supplierNote,
    'restock_purchase_id': b.restockPurchaseId,
    'updated_at': (b.updatedAt ?? DateTime.now().toUtc())
        .toUtc()
        .toIso8601String(),
    'deleted_at': b.deletedAt?.toUtc().toIso8601String(),
  };

  static Map<String, dynamic> salePayload(Sale s) => {
    'id': s.id,
    'created_at': s.createdAt.toUtc().toIso8601String(),
    'exact_total_centavos': s.exactTotalCentavos,
    'charged_centavos': s.chargedCentavos,
    'paid_centavos': s.paidCentavos,
    'change_centavos': s.changeCentavos,
    'voided': s.voided,
    'edited_at': s.editedAt?.toUtc().toIso8601String(),
    'edit_count': s.editCount,
    'updated_at': (s.updatedAt ?? DateTime.now().toUtc())
        .toUtc()
        .toIso8601String(),
    'deleted_at': s.deletedAt?.toUtc().toIso8601String(),
  };

  static Map<String, dynamic> saleItemPayload(SaleItem i) => {
    'id': i.id,
    'sale_id': i.saleId,
    'product_id': i.productId,
    'product_name_snapshot': i.productNameSnapshot,
    'grams': i.grams,
    'price_per_kg_centavos': i.pricePerKgCentavos,
    'capital_per_kg_centavos': i.capitalPerKgCentavos,
    'updated_at': (i.updatedAt ?? DateTime.now().toUtc())
        .toUtc()
        .toIso8601String(),
    'deleted_at': i.deletedAt?.toUtc().toIso8601String(),
  };

  static Map<String, dynamic> saleEditPayload(SaleEdit e) => {
    'id': e.id,
    'sale_id': e.saleId,
    'edited_at': e.editedAt.toUtc().toIso8601String(),
    'before_json': jsonDecode(e.beforeJson),
    'after_json': jsonDecode(e.afterJson),
    'reason': e.reason,
  };

  static Map<String, dynamic> expensePayload(Expense e) => {
    'id': e.id,
    'date': e.date.toUtc().toIso8601String(),
    'type': e.type,
    'amount_centavos': e.amountCentavos,
    'note': e.note,
    'product_id': e.productId,
    'grams': e.grams,
    'capital_per_kg_centavos': e.capitalPerKgCentavos,
    'updated_at': (e.updatedAt ?? DateTime.now().toUtc())
        .toUtc()
        .toIso8601String(),
    'deleted_at': e.deletedAt?.toUtc().toIso8601String(),
  };

  static Map<String, dynamic> payoutPayload(Payout p) => {
    'id': p.id,
    'date': p.date.toUtc().toIso8601String(),
    'to_parents_centavos': p.toParentsCentavos,
    'salary_centavos': p.salaryCentavos,
    'reserve_centavos': p.reserveCentavos,
    'locked': p.locked,
    'updated_at': (p.updatedAt ?? DateTime.now().toUtc())
        .toUtc()
        .toIso8601String(),
    'deleted_at': p.deletedAt?.toUtc().toIso8601String(),
  };

  static Map<String, dynamic> settingsPayload(Setting s) => {
    'id': s.id,
    'salary_mode': s.salaryMode,
    'salary_percent_basis_points': s.salaryPercentBasisPoints,
    'fixed_daily_salary_centavos': s.fixedDailySalaryCentavos,
    'updated_at': (s.updatedAt ?? DateTime.now().toUtc())
        .toUtc()
        .toIso8601String(),
  };
}
