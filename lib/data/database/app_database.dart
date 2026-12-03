import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'tables.dart';

part 'app_database.g.dart';

@DriftDatabase(
  tables: [
    Products,
    CapitalHistory,
    Sales,
    SaleItems,
    SaleEdits,
    Expenses,
    RestockPurchases,
    StockBatches,
    Payouts,
    Settings,
    OutboxItems,
    SyncStates,
  ],
)
class AppDatabase extends _$AppDatabase {
  static const _migUuid = Uuid();

  AppDatabase([QueryExecutor? e]) : super(e ?? _openConnection());

  @override
  int get schemaVersion => 6;

  @override
  MigrationStrategy get migration {
    return MigrationStrategy(
      onCreate: (Migrator m) async {
        await m.createAll();
        await _seedDefaults();
      },
      onUpgrade: (Migrator m, int from, int to) async {
        if (from < 2) {
          await _safeAddColumnBySql('sales', 'edited_at INTEGER');
          await _safeAddColumnBySql(
            'sales',
            'edit_count INTEGER NOT NULL DEFAULT 0',
          );
          await _safeCreateV5SaleEdits();
        }
        if (from < 3) {
          await _safeAddColumnBySql('products', 'image_path TEXT');
        }
        if (from < 4) {
          for (final stmt in const [
            'ALTER TABLE products ADD COLUMN sync_id TEXT;',
            'ALTER TABLE products ADD COLUMN updated_at INTEGER;',
            'ALTER TABLE products ADD COLUMN deleted_at INTEGER;',
            'ALTER TABLE capital_history ADD COLUMN sync_id TEXT;',
            'ALTER TABLE capital_history ADD COLUMN updated_at INTEGER;',
            'ALTER TABLE sales ADD COLUMN sync_id TEXT;',
            'ALTER TABLE sales ADD COLUMN updated_at INTEGER;',
            'ALTER TABLE sales ADD COLUMN deleted_at INTEGER;',
            'ALTER TABLE sale_items ADD COLUMN sync_id TEXT;',
            'ALTER TABLE sale_items ADD COLUMN updated_at INTEGER;',
            'ALTER TABLE sale_items ADD COLUMN deleted_at INTEGER;',
            'ALTER TABLE sale_edits ADD COLUMN sync_id TEXT;',
            'ALTER TABLE expenses ADD COLUMN sync_id TEXT;',
            'ALTER TABLE expenses ADD COLUMN updated_at INTEGER;',
            'ALTER TABLE expenses ADD COLUMN deleted_at INTEGER;',
            'ALTER TABLE restock_purchases ADD COLUMN sync_id TEXT;',
            'ALTER TABLE restock_purchases ADD COLUMN updated_at INTEGER;',
            'ALTER TABLE restock_purchases ADD COLUMN deleted_at INTEGER;',
            'ALTER TABLE payouts ADD COLUMN sync_id TEXT;',
            'ALTER TABLE payouts ADD COLUMN updated_at INTEGER;',
            'ALTER TABLE payouts ADD COLUMN deleted_at INTEGER;',
            'ALTER TABLE settings ADD COLUMN sync_id TEXT;',
            'ALTER TABLE settings ADD COLUMN updated_at INTEGER;',
          ]) {
            await _safeExecStatement(stmt);
          }
          await _safeExecStatement('''
            CREATE TABLE IF NOT EXISTS outbox_items (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              entity_type TEXT NOT NULL,
              entity_sync_id TEXT NOT NULL,
              action TEXT NOT NULL,
              payload_json TEXT NOT NULL,
              created_at INTEGER NOT NULL
            );
          ''');
          await _safeExecStatement('''
            CREATE TABLE IF NOT EXISTS sync_states (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              last_synced_at INTEGER,
              last_sync_status TEXT,
              last_error_message TEXT
            );
          ''');
        }
        if (from < 5) {
          await _safeExecStatement('''
            CREATE TABLE IF NOT EXISTS stock_batches (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              sync_id TEXT,
              product_id INTEGER NOT NULL REFERENCES products(id),
              date INTEGER NOT NULL,
              initial_grams INTEGER NOT NULL,
              remaining_grams INTEGER NOT NULL,
              cost_per_kg_centavos INTEGER NOT NULL,
              total_cost_centavos INTEGER NOT NULL,
              supplier_note TEXT,
              restock_purchase_id INTEGER REFERENCES restock_purchases(id),
              updated_at INTEGER,
              deleted_at INTEGER
            );
          ''');
        }
        if (from < 6) {
          await _migrateToV6UuidSchema(m);
        }
      },
      beforeOpen: (details) async {
        // Enforce foreign key constraints in SQLite
        await customStatement('PRAGMA foreign_keys = ON;');
        // Indexes on hot query & outbox paths
        await customStatement(
          'CREATE INDEX IF NOT EXISTS sales_created_at_idx ON sales (created_at);',
        );
        await customStatement(
          'CREATE INDEX IF NOT EXISTS expenses_date_idx ON expenses (date);',
        );
        await customStatement(
          'CREATE INDEX IF NOT EXISTS sale_edits_sale_id_idx ON sale_edits (sale_id);',
        );
        await customStatement(
          'CREATE INDEX IF NOT EXISTS stock_batches_product_id_idx ON stock_batches (product_id);',
        );
        await customStatement(
          'CREATE INDEX IF NOT EXISTS outbox_items_queue_idx ON outbox_items (status, next_retry_at, created_at);',
        );
      },
    );
  }

  Future<void> _safeAddColumnBySql(String table, String columnDef) async {
    final colName = columnDef.split(' ').first;
    await _safeExecStatement(
      'ALTER TABLE $table ADD COLUMN $colName ${columnDef.substring(colName.length)};',
    );
  }

  Future<void> _safeCreateV5SaleEdits() async {
    await _safeExecStatement('''
      CREATE TABLE IF NOT EXISTS sale_edits (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        sale_id INTEGER NOT NULL REFERENCES sales(id),
        edited_at INTEGER NOT NULL,
        before_json TEXT NOT NULL,
        after_json TEXT NOT NULL,
        reason TEXT
      );
    ''');
  }

  Future<void> _safeExecStatement(String sql) async {
    try {
      await customStatement(sql);
    } catch (e) {
      final msg = e.toString().toLowerCase();
      if (msg.contains('duplicate column name') ||
          msg.contains('already exists')) {
        return;
      }
      rethrow;
    }
  }

  DateTime? _readNullableDateTime(dynamic raw) {
    if (raw == null) return null;
    return typeMapping.read(DriftSqlType.dateTime, raw);
  }

  DateTime _readDateTime(dynamic raw) {
    return typeMapping.read(DriftSqlType.dateTime, raw)!;
  }

  bool _readBool(dynamic raw) {
    return typeMapping.read(DriftSqlType.bool, raw) ?? false;
  }

  String _assignUuid(
    Map<int, String> lookup,
    Set<String> usedUuids,
    int oldId,
    String? candidateSyncId,
  ) {
    if (lookup.containsKey(oldId)) return lookup[oldId]!;
    final trimmed = candidateSyncId?.trim();
    final assigned =
        (trimmed != null && trimmed.isNotEmpty && !usedUuids.contains(trimmed))
        ? trimmed
        : _migUuid.v4();
    lookup[oldId] = assigned;
    usedUuids.add(assigned);
    return assigned;
  }

  String _remapSaleEditSnapshotJson(
    String rawJson,
    Map<int, String> saleMap,
    Map<int, String> itemMap,
    Map<int, String> prodMap,
  ) {
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) return rawJson;
      final copy = Map<String, dynamic>.from(decoded);
      final oldSaleId = copy['id'];
      if (oldSaleId is int && saleMap.containsKey(oldSaleId)) {
        copy['id'] = saleMap[oldSaleId];
      }
      final rawLines = copy['lines'];
      if (rawLines is List) {
        final mappedLines = <Map<String, dynamic>>[];
        for (final entry in rawLines) {
          if (entry is Map) {
            final line = Map<String, dynamic>.from(entry);
            final oldLineId = line['id'];
            if (oldLineId is int) {
              line['id'] = itemMap[oldLineId] ?? _migUuid.v4();
            }
            final oldProdId = line['product_id'];
            if (oldProdId is int && prodMap.containsKey(oldProdId)) {
              line['product_id'] = prodMap[oldProdId];
            }
            mappedLines.add(line);
          }
        }
        copy['lines'] = mappedLines;
      }
      return jsonEncode(copy);
    } catch (_) {
      return rawJson;
    }
  }

  /// Migrates v5 integer auto-increment tables into v6 true UUID primary key tables.
  Future<void> _migrateToV6UuidSchema(Migrator m) async {
    final nowUtc = DateTime.now().toUtc();

    final oldProducts = await customSelect('SELECT * FROM products').get();
    final oldCapital = await customSelect('SELECT * FROM capital_history')
        .get();
    final oldRestocks = await customSelect('SELECT * FROM restock_purchases')
        .get();
    final oldBatches = await customSelect('SELECT * FROM stock_batches').get();
    final oldSales = await customSelect('SELECT * FROM sales').get();
    final oldItems = await customSelect('SELECT * FROM sale_items').get();
    final oldEdits = await customSelect('SELECT * FROM sale_edits').get();
    final oldExpenses = await customSelect('SELECT * FROM expenses').get();
    final oldPayouts = await customSelect('SELECT * FROM payouts').get();
    final oldSettings = await customSelect('SELECT * FROM settings').get();
    final oldSyncStates = await customSelect(
      'SELECT * FROM sync_states LIMIT 1',
    ).get();

    final usedUuids = <String>{};
    final prodMap = <int, String>{};
    final capMap = <int, String>{};
    final restockMap = <int, String>{};
    final batchMap = <int, String>{};
    final saleMap = <int, String>{};
    final itemMap = <int, String>{};
    final editMap = <int, String>{};
    final expenseMap = <int, String>{};
    final payoutMap = <int, String>{};
    final settingMap = <int, String>{};

    for (final r in oldProducts) {
      _assignUuid(
        prodMap,
        usedUuids,
        r.data['id'] as int,
        r.data['sync_id'] as String?,
      );
    }
    for (final r in oldCapital) {
      _assignUuid(
        capMap,
        usedUuids,
        r.data['id'] as int,
        r.data['sync_id'] as String?,
      );
    }
    for (final r in oldRestocks) {
      _assignUuid(
        restockMap,
        usedUuids,
        r.data['id'] as int,
        r.data['sync_id'] as String?,
      );
    }
    for (final r in oldBatches) {
      _assignUuid(
        batchMap,
        usedUuids,
        r.data['id'] as int,
        r.data['sync_id'] as String?,
      );
    }
    for (final r in oldSales) {
      _assignUuid(
        saleMap,
        usedUuids,
        r.data['id'] as int,
        r.data['sync_id'] as String?,
      );
    }
    for (final r in oldItems) {
      _assignUuid(
        itemMap,
        usedUuids,
        r.data['id'] as int,
        r.data['sync_id'] as String?,
      );
    }
    for (final r in oldEdits) {
      _assignUuid(
        editMap,
        usedUuids,
        r.data['id'] as int,
        r.data['sync_id'] as String?,
      );
    }
    for (final r in oldExpenses) {
      _assignUuid(
        expenseMap,
        usedUuids,
        r.data['id'] as int,
        r.data['sync_id'] as String?,
      );
    }
    for (final r in oldPayouts) {
      _assignUuid(
        payoutMap,
        usedUuids,
        r.data['id'] as int,
        r.data['sync_id'] as String?,
      );
    }
    for (final r in oldSettings) {
      _assignUuid(
        settingMap,
        usedUuids,
        r.data['id'] as int,
        r.data['sync_id'] as String?,
      );
    }

    const oldTablesInDropOrder = [
      'outbox_items',
      'sync_states',
      'sale_edits',
      'sale_items',
      'sales',
      'capital_history',
      'stock_batches',
      'expenses',
      'restock_purchases',
      'payouts',
      'settings',
      'products',
    ];

    for (final tbl in oldTablesInDropOrder) {
      await customStatement('ALTER TABLE $tbl RENAME TO ${tbl}_old_v5;');
    }

    await m.createAll();

    // Re-insert in topological parent-before-child order
    for (final r in oldProducts) {
      final d = r.data;
      await into(products).insert(
        ProductsCompanion.insert(
          id: Value(prodMap[d['id'] as int]!),
          name: d['name'] as String,
          defaultPriceCentavos: d['default_price_centavos'] as int,
          capitalCentavos: d['capital_centavos'] as int,
          sortOrder: Value(d['sort_order'] as int? ?? 0),
          archived: Value(_readBool(d['archived'])),
          imagePath: Value(d['image_path'] as String?),
          imageHash: const Value(null),
          updatedAt: Value(_readNullableDateTime(d['updated_at']) ?? nowUtc),
          deletedAt: Value(_readNullableDateTime(d['deleted_at'])),
        ),
      );
    }

    for (final r in oldSettings) {
      final d = r.data;
      await into(settings).insert(
        SettingsCompanion.insert(
          id: Value(settingMap[d['id'] as int]!),
          salaryMode: Value(d['salary_mode'] as String? ?? 'percent'),
          salaryPercentBasisPoints: Value(
            d['salary_percent_basis_points'] as int? ?? 3000,
          ),
          fixedDailySalaryCentavos: Value(
            d['fixed_daily_salary_centavos'] as int? ?? 0,
          ),
          updatedAt: Value(_readNullableDateTime(d['updated_at']) ?? nowUtc),
        ),
      );
    }

    for (final r in oldRestocks) {
      final d = r.data;
      await into(restockPurchases).insert(
        RestockPurchasesCompanion.insert(
          id: Value(restockMap[d['id'] as int]!),
          date: _readDateTime(d['date']),
          amountCentavos: d['amount_centavos'] as int,
          note: Value(d['note'] as String?),
          updatedAt: Value(_readNullableDateTime(d['updated_at']) ?? nowUtc),
          deletedAt: Value(_readNullableDateTime(d['deleted_at'])),
        ),
      );
    }

    for (final r in oldBatches) {
      final d = r.data;
      final oldProdId = d['product_id'] as int;
      final oldRestockId = d['restock_purchase_id'] as int?;
      await into(stockBatches).insert(
        StockBatchesCompanion.insert(
          id: Value(batchMap[d['id'] as int]!),
          productId: prodMap[oldProdId]!,
          date: _readDateTime(d['date']),
          initialGrams: d['initial_grams'] as int,
          remainingGrams: d['remaining_grams'] as int,
          costPerKgCentavos: d['cost_per_kg_centavos'] as int,
          totalCostCentavos: d['total_cost_centavos'] as int,
          supplierNote: Value(d['supplier_note'] as String?),
          restockPurchaseId: Value(
            oldRestockId != null ? restockMap[oldRestockId] : null,
          ),
          updatedAt: Value(_readNullableDateTime(d['updated_at']) ?? nowUtc),
          deletedAt: Value(_readNullableDateTime(d['deleted_at'])),
        ),
      );
    }

    for (final r in oldCapital) {
      final d = r.data;
      await into(capitalHistory).insert(
        CapitalHistoryCompanion.insert(
          id: Value(capMap[d['id'] as int]!),
          productId: prodMap[d['product_id'] as int]!,
          oldCentavos: d['old_centavos'] as int,
          newCentavos: d['new_centavos'] as int,
          changedAt: _readDateTime(d['changed_at']),
          updatedAt: Value(_readNullableDateTime(d['updated_at']) ?? nowUtc),
        ),
      );
    }

    for (final r in oldSales) {
      final d = r.data;
      await into(sales).insert(
        SalesCompanion.insert(
          id: Value(saleMap[d['id'] as int]!),
          createdAt: _readDateTime(d['created_at']),
          exactTotalCentavos: d['exact_total_centavos'] as int,
          chargedCentavos: d['charged_centavos'] as int,
          paidCentavos: d['paid_centavos'] as int,
          changeCentavos: d['change_centavos'] as int,
          voided: Value(_readBool(d['voided'])),
          editedAt: Value(_readNullableDateTime(d['edited_at'])),
          editCount: Value(d['edit_count'] as int? ?? 0),
          updatedAt: Value(_readNullableDateTime(d['updated_at']) ?? nowUtc),
          deletedAt: Value(_readNullableDateTime(d['deleted_at'])),
        ),
      );
    }

    for (final r in oldItems) {
      final d = r.data;
      await into(saleItems).insert(
        SaleItemsCompanion.insert(
          id: Value(itemMap[d['id'] as int]!),
          saleId: saleMap[d['sale_id'] as int]!,
          productId: prodMap[d['product_id'] as int]!,
          productNameSnapshot: d['product_name_snapshot'] as String,
          grams: d['grams'] as int,
          pricePerKgCentavos: d['price_per_kg_centavos'] as int,
          capitalPerKgCentavos: d['capital_per_kg_centavos'] as int,
          updatedAt: Value(_readNullableDateTime(d['updated_at']) ?? nowUtc),
          deletedAt: Value(_readNullableDateTime(d['deleted_at'])),
        ),
      );
    }

    for (final r in oldEdits) {
      final d = r.data;
      await into(saleEdits).insert(
        SaleEditsCompanion.insert(
          id: Value(editMap[d['id'] as int]!),
          saleId: saleMap[d['sale_id'] as int]!,
          editedAt: _readDateTime(d['edited_at']),
          beforeJson: _remapSaleEditSnapshotJson(
            d['before_json'] as String,
            saleMap,
            itemMap,
            prodMap,
          ),
          afterJson: _remapSaleEditSnapshotJson(
            d['after_json'] as String,
            saleMap,
            itemMap,
            prodMap,
          ),
          reason: Value(d['reason'] as String?),
        ),
      );
    }

    for (final r in oldExpenses) {
      final d = r.data;
      final oldProdId = d['product_id'] as int?;
      await into(expenses).insert(
        ExpensesCompanion.insert(
          id: Value(expenseMap[d['id'] as int]!),
          date: _readDateTime(d['date']),
          type: d['type'] as String,
          amountCentavos: d['amount_centavos'] as int,
          note: Value(d['note'] as String?),
          productId: Value(oldProdId != null ? prodMap[oldProdId] : null),
          grams: Value(d['grams'] as int?),
          capitalPerKgCentavos: Value(d['capital_per_kg_centavos'] as int?),
          updatedAt: Value(_readNullableDateTime(d['updated_at']) ?? nowUtc),
          deletedAt: Value(_readNullableDateTime(d['deleted_at'])),
        ),
      );
    }

    for (final r in oldPayouts) {
      final d = r.data;
      await into(payouts).insert(
        PayoutsCompanion.insert(
          id: Value(payoutMap[d['id'] as int]!),
          date: _readDateTime(d['date']),
          toParentsCentavos: d['to_parents_centavos'] as int,
          salaryCentavos: d['salary_centavos'] as int,
          reserveCentavos: d['reserve_centavos'] as int,
          locked: Value(_readBool(d['locked'])),
          updatedAt: Value(_readNullableDateTime(d['updated_at']) ?? nowUtc),
          deletedAt: Value(_readNullableDateTime(d['deleted_at'])),
        ),
      );
    }

    if (oldSyncStates.isNotEmpty) {
      final st = oldSyncStates.first.data;
      await into(syncStates).insert(
        SyncStatesCompanion.insert(
          id: const Value(1),
          lastServerSeq: const Value(0),
          lastSyncedAt: Value(_readNullableDateTime(st['last_synced_at'])),
          lastSyncStatus: Value(st['last_sync_status'] as String?),
          lastErrorMessage: Value(st['last_error_message'] as String?),
        ),
      );
    }

    for (final tbl in oldTablesInDropOrder) {
      await customStatement('DROP TABLE IF EXISTS ${tbl}_old_v5;');
    }
  }

  /// Seeds default starter products and initial settings.
  Future<void> _seedDefaults() async {
    final nowUtc = DateTime.now().toUtc();
    final starterProducts = [
      ProductsCompanion.insert(
        name: 'Cardava',
        defaultPriceCentavos: 3000, // P30.00/kg
        capitalCentavos: 2000, // P20.00/kg
        sortOrder: const Value(0),
        updatedAt: Value(nowUtc),
      ),
      ProductsCompanion.insert(
        name: 'Binanggay',
        defaultPriceCentavos: 3500, // P35.00/kg
        capitalCentavos: 2500, // P25.00/kg
        sortOrder: const Value(1),
        updatedAt: Value(nowUtc),
      ),
      ProductsCompanion.insert(
        name: 'Tundan',
        defaultPriceCentavos: 4000, // P40.00/kg
        capitalCentavos: 3000, // P30.00/kg
        sortOrder: const Value(2),
        updatedAt: Value(nowUtc),
      ),
      ProductsCompanion.insert(
        name: 'Sab-a',
        defaultPriceCentavos: 3000, // P30.00/kg
        capitalCentavos: 2000, // P20.00/kg
        sortOrder: const Value(3),
        updatedAt: Value(nowUtc),
      ),
      ProductsCompanion.insert(
        name: 'Mundo',
        defaultPriceCentavos: 3500, // P35.00/kg
        capitalCentavos: 2500, // P25.00/kg
        sortOrder: const Value(4),
        updatedAt: Value(nowUtc),
      ),
      ProductsCompanion.insert(
        name: 'Lube',
        defaultPriceCentavos: 3000, // P30.00/kg
        capitalCentavos: 2000, // P20.00/kg
        sortOrder: const Value(5),
        updatedAt: Value(nowUtc),
      ),
    ];

    for (final p in starterProducts) {
      await into(products).insert(p);
    }

    await into(settings).insert(
      SettingsCompanion.insert(
        salaryMode: const Value('percent'),
        salaryPercentBasisPoints: const Value(3000),
        fixedDailySalaryCentavos: const Value(0),
        updatedAt: Value(nowUtc),
      ),
    );
  }

  // --- Common Database Queries ---

  /// Retrieves all non-deleted active products ordered by sort_order.
  Future<List<Product>> getAllActiveProducts() {
    return (select(products)
          ..where((p) => p.archived.equals(false) & p.deletedAt.isNull())
          ..orderBy([(p) => OrderingTerm(expression: p.sortOrder)]))
        .get();
  }

  /// Retrieves the single application settings record.
  Future<Setting> getSettings() {
    return select(settings).getSingle();
  }
}

LazyDatabase _openConnection() {
  return LazyDatabase(() async {
    final dbFolder = await getApplicationDocumentsDirectory();
    final file = File(p.join(dbFolder.path, 'pos_banana.sqlite'));
    return NativeDatabase.createInBackground(file);
  });
}
