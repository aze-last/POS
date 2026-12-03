import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';

import '../../domain/models/product_validator.dart';
import '../database/app_database.dart';
import '../database/outbox_writer.dart';

/// Exception thrown when product data violates business rules.
class ProductValidationException implements Exception {
  final String message;
  const ProductValidationException(this.message);

  @override
  String toString() => message;
}

/// Repository managing product catalog, pricing, and immutable capital history.
///
/// Adheres strictly to:
/// - Soft-archive / soft-delete tombstones (`deletedAt`), never hard-delete
/// - Capital updates write to `capital_history`
/// - Every write enqueues `outbox_items` inside the same transaction
/// - Price and capital must be strictly > 0
/// - Product names must be unique among active products (case-insensitively)
class ProductRepository {
  final AppDatabase _db;

  ProductRepository(this._db);

  String? _computeImageHash(String? imagePath) {
    if (imagePath == null || imagePath.isEmpty) return null;
    try {
      final file = File(imagePath);
      if (!file.existsSync()) return null;
      return sha256.convert(file.readAsBytesSync()).toString();
    } catch (_) {
      return null;
    }
  }

  /// Fetches all non-deleted active products ordered by sortOrder.
  Future<List<Product>> getActiveProducts() {
    return (_db.select(_db.products)
          ..where((p) => p.archived.equals(false) & p.deletedAt.isNull())
          ..orderBy([(p) => OrderingTerm(expression: p.sortOrder)]))
        .get();
  }

  /// Streams active products for real-time reactive UI updates.
  Stream<List<Product>> watchActiveProducts() {
    return (_db.select(_db.products)
          ..where((p) => p.archived.equals(false) & p.deletedAt.isNull())
          ..orderBy([(p) => OrderingTerm(expression: p.sortOrder)]))
        .watch();
  }

  /// Fetches all non-deleted archived products.
  Future<List<Product>> getArchivedProducts() {
    return (_db.select(_db.products)
          ..where((p) => p.archived.equals(true) & p.deletedAt.isNull())
          ..orderBy([(p) => OrderingTerm(expression: p.sortOrder)]))
        .get();
  }

  /// Streams archived products for reactive updates.
  Stream<List<Product>> watchArchivedProducts() {
    return (_db.select(_db.products)
          ..where((p) => p.archived.equals(true) & p.deletedAt.isNull())
          ..orderBy([(p) => OrderingTerm(expression: p.sortOrder)]))
        .watch();
  }

  /// Retrieves a single non-deleted product by UUID.
  Future<Product?> getProductById(String id) {
    return (_db.select(
      _db.products,
    )..where((p) => p.id.equals(id) & p.deletedAt.isNull())).getSingleOrNull();
  }

  /// Creates a new product at the end of the catalog.
  Future<Product> createProduct({
    required String name,
    required int defaultPriceCentavos,
    required int capitalCentavos,
    String? imagePath,
  }) async {
    final nameErr = ProductValidator.validateName(name);
    if (nameErr != null) throw ProductValidationException(nameErr);

    final priceErr = ProductValidator.validatePriceCentavos(
      defaultPriceCentavos,
    );
    if (priceErr != null) throw ProductValidationException(priceErr);

    final capErr = ProductValidator.validateCapitalCentavos(capitalCentavos);
    if (capErr != null) throw ProductValidationException(capErr);

    final cleanName = name.trim();

    final active = await getActiveProducts();
    final lowerName = cleanName.toLowerCase();
    if (active.any((p) => p.name.toLowerCase() == lowerName)) {
      throw ProductValidationException(
        'An active product with the name "$cleanName" already exists',
      );
    }

    final maxSortOrderResult = await _db
        .customSelect(
          'SELECT MAX(sort_order) as max_order FROM products WHERE archived = 0 AND deleted_at IS NULL',
        )
        .getSingleOrNull();
    final nextSortOrder =
        (maxSortOrderResult?.data['max_order'] as int? ?? -1) + 1;
    final nowUtc = DateTime.now().toUtc();
    final imageHash = _computeImageHash(imagePath);

    return _db.transaction(() async {
      final created = await _db
          .into(_db.products)
          .insertReturning(
            ProductsCompanion.insert(
              name: cleanName,
              defaultPriceCentavos: defaultPriceCentavos,
              capitalCentavos: capitalCentavos,
              sortOrder: Value(nextSortOrder),
              archived: const Value(false),
              imagePath: Value(imagePath),
              imageHash: Value(imageHash),
              updatedAt: Value(nowUtc),
            ),
          );

      await OutboxWriter(_db).enqueueUpsert(
        entityType: 'products',
        entityId: created.id,
        payload: OutboxWriter.productPayload(created),
        baseUpdatedAt: nowUtc,
      );

      return created;
    });
  }

  /// Updates product details. If capital changes, records an immutable entry in capital_history.
  Future<Product> updateProduct({
    required String id,
    required String name,
    required int defaultPriceCentavos,
    required int capitalCentavos,
    String? imagePath,
    bool updateImage = false,
  }) async {
    final nameErr = ProductValidator.validateName(name);
    if (nameErr != null) throw ProductValidationException(nameErr);

    final priceErr = ProductValidator.validatePriceCentavos(
      defaultPriceCentavos,
    );
    if (priceErr != null) throw ProductValidationException(priceErr);

    final capErr = ProductValidator.validateCapitalCentavos(capitalCentavos);
    if (capErr != null) throw ProductValidationException(capErr);

    final cleanName = name.trim();

    final current = await getProductById(id);
    if (current == null) {
      throw ProductValidationException('Product with id $id not found');
    }

    final active = await getActiveProducts();
    final lowerName = cleanName.toLowerCase();
    if (active.any((p) => p.id != id && p.name.toLowerCase() == lowerName)) {
      throw ProductValidationException(
        'Another active product named "$cleanName" already exists',
      );
    }

    final nowUtc = DateTime.now().toUtc();
    final nextImageHash = updateImage
        ? _computeImageHash(imagePath)
        : current.imageHash;

    return _db.transaction(() async {
      final outbox = OutboxWriter(_db);

      if (current.capitalCentavos != capitalCentavos) {
        final history = await _db
            .into(_db.capitalHistory)
            .insertReturning(
              CapitalHistoryCompanion.insert(
                productId: id,
                oldCentavos: current.capitalCentavos,
                newCentavos: capitalCentavos,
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
      }

      await (_db.update(_db.products)..where((p) => p.id.equals(id))).write(
        ProductsCompanion(
          name: Value(cleanName),
          defaultPriceCentavos: Value(defaultPriceCentavos),
          capitalCentavos: Value(capitalCentavos),
          imagePath: updateImage ? Value(imagePath) : const Value.absent(),
          imageHash: updateImage ? Value(nextImageHash) : const Value.absent(),
          updatedAt: Value(nowUtc),
        ),
      );

      final updated = (await getProductById(id))!;
      await outbox.enqueueUpsert(
        entityType: 'products',
        entityId: updated.id,
        payload: OutboxWriter.productPayload(updated),
        baseUpdatedAt: nowUtc,
      );

      return updated;
    });
  }

  /// Soft-archives product to hide it from the active POS screen while preserving sales history.
  Future<void> archiveProduct(String id) async {
    final nowUtc = DateTime.now().toUtc();
    await _db.transaction(() async {
      await (_db.update(_db.products)..where((p) => p.id.equals(id))).write(
        ProductsCompanion(
          archived: const Value(true),
          updatedAt: Value(nowUtc),
          deletedAt: const Value(null),
        ),
      );
      final updated = await (_db.select(
        _db.products,
      )..where((p) => p.id.equals(id))).getSingleOrNull();
      if (updated != null) {
        await OutboxWriter(_db).enqueueUpsert(
          entityType: 'products',
          entityId: updated.id,
          payload: OutboxWriter.productPayload(updated),
          baseUpdatedAt: nowUtc,
        );
      }
    });
  }

  /// Restores an archived product to the active catalog at the end of sort order.
  Future<void> restoreProduct(String id) async {
    final product = await getProductById(id);
    if (product == null) return;

    final active = await getActiveProducts();
    final lowerName = product.name.toLowerCase();
    if (active.any((p) => p.name.toLowerCase() == lowerName)) {
      throw ProductValidationException(
        'Cannot restore: An active product with the name "${product.name}" already exists',
      );
    }

    final maxSortOrderResult = await _db
        .customSelect(
          'SELECT MAX(sort_order) as max_order FROM products WHERE archived = 0 AND deleted_at IS NULL',
        )
        .getSingleOrNull();
    final nextSortOrder =
        (maxSortOrderResult?.data['max_order'] as int? ?? -1) + 1;
    final nowUtc = DateTime.now().toUtc();

    await _db.transaction(() async {
      await (_db.update(_db.products)..where((p) => p.id.equals(id))).write(
        ProductsCompanion(
          archived: const Value(false),
          sortOrder: Value(nextSortOrder),
          updatedAt: Value(nowUtc),
          deletedAt: const Value(null),
        ),
      );
      final updated = (await getProductById(id))!;
      await OutboxWriter(_db).enqueueUpsert(
        entityType: 'products',
        entityId: updated.id,
        payload: OutboxWriter.productPayload(updated),
        baseUpdatedAt: nowUtc,
      );
    });
  }

  /// Checks whether a product has any associated sales items, expenses, or stock batches.
  Future<bool> hasSalesOrExpenses(String id) async {
    final saleItem = await (_db.select(
      _db.saleItems,
    )..where((i) => i.productId.equals(id) & i.deletedAt.isNull())).get();
    if (saleItem.isNotEmpty) return true;
    final expense = await (_db.select(
      _db.expenses,
    )..where((e) => e.productId.equals(id) & e.deletedAt.isNull())).get();
    if (expense.isNotEmpty) return true;
    final batches = await (_db.select(
      _db.stockBatches,
    )..where((b) => b.productId.equals(id) & b.deletedAt.isNull())).get();
    return batches.isNotEmpty;
  }

  /// Soft-deletes an unreferenced product (with tombstone) or archives a used one.
  Future<bool> deleteProduct(String id) async {
    final isUsed = await hasSalesOrExpenses(id);
    if (isUsed) {
      await archiveProduct(id);
      return false; // Soft-archived
    }

    final nowUtc = DateTime.now().toUtc();
    await _db.transaction(() async {
      await (_db.update(_db.products)..where((p) => p.id.equals(id))).write(
        ProductsCompanion(
          archived: const Value(true),
          deletedAt: Value(nowUtc),
          updatedAt: Value(nowUtc),
        ),
      );
      final deletedRow = await (_db.select(
        _db.products,
      )..where((p) => p.id.equals(id))).getSingleOrNull();
      if (deletedRow != null) {
        await OutboxWriter(_db).enqueueDelete(
          entityType: 'products',
          entityId: deletedRow.id,
          payload: OutboxWriter.productPayload(deletedRow),
          baseUpdatedAt: nowUtc,
        );
      }
    });
    return true;
  }

  /// Updates the sort_order of active products after validating the list.
  Future<void> reorderProducts(List<String> orderedIds) async {
    final active = await getActiveProducts();
    final activeIds = active.map((p) => p.id).toSet();

    if (orderedIds.length != active.length ||
        orderedIds.toSet().length != orderedIds.length ||
        !orderedIds.every(activeIds.contains)) {
      throw const ProductValidationException(
        'Reorder list must contain all active product IDs exactly once',
      );
    }

    final nowUtc = DateTime.now().toUtc();
    await _db.transaction(() async {
      final outbox = OutboxWriter(_db);
      for (int i = 0; i < orderedIds.length; i++) {
        final pid = orderedIds[i];
        await (_db.update(_db.products)..where((p) => p.id.equals(pid))).write(
          ProductsCompanion(sortOrder: Value(i), updatedAt: Value(nowUtc)),
        );
        final updated = (await getProductById(pid))!;
        await outbox.enqueueUpsert(
          entityType: 'products',
          entityId: updated.id,
          payload: OutboxWriter.productPayload(updated),
          baseUpdatedAt: nowUtc,
        );
      }
    });
  }

  /// Retrieves the capital change history for a product.
  Future<List<CapitalHistoryData>> getCapitalHistory(String productId) {
    return (_db.select(_db.capitalHistory)
          ..where((h) => h.productId.equals(productId))
          ..orderBy([
            (h) =>
                OrderingTerm(expression: h.changedAt, mode: OrderingMode.desc),
            (h) => OrderingTerm(
              expression: const CustomExpression<int>('rowid'),
              mode: OrderingMode.desc,
            ),
          ]))
        .get();
  }
}
