import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pos/data/database/app_database.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('pos_mig_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('migration from v1 to v4 succeeds on disk file', () async {
    final file = File('${tempDir.path}/v1.sqlite');
    // Open and write schema v1
    final rawDb1 = NativeDatabase(file);
    final dbV1 = _V1Db(rawDb1);
    await dbV1.customStatement('SELECT 1;');
    await dbV1.close();

    // Now open with AppDatabase (v4)
    final rawDb4 = NativeDatabase(file);
    final dbV4 = AppDatabase(rawDb4);
    try {
      await dbV4.customStatement('SELECT 1;');
      final prods = await dbV4.select(dbV4.products).get();
      expect(prods, isEmpty);
    } finally {
      await dbV4.close();
    }
  });

  test('migration from v4 to v5 creates stock_batches table', () async {
    final file = File('${tempDir.path}/v4.sqlite');
    final rawDb4 = NativeDatabase(file);
    final dbV4 = _V4Db(rawDb4);
    await dbV4.customStatement('SELECT 1;');
    await dbV4.close();

    final rawDb5 = NativeDatabase(file);
    final dbV5 = AppDatabase(rawDb5);
    try {
      final batches = await dbV5.select(dbV5.stockBatches).get();
      expect(batches, isEmpty);
    } finally {
      await dbV5.close();
    }
  });

  test('migration from v2 to v4 succeeds on disk file', () async {
    final file = File('${tempDir.path}/v2.sqlite');
    final rawDb2 = NativeDatabase(file);
    final dbV2 = _V2Db(rawDb2);
    await dbV2.customStatement('SELECT 1;');
    await dbV2.close();

    final rawDb4 = NativeDatabase(file);
    final dbV4 = AppDatabase(rawDb4);
    try {
      await dbV4.customStatement('SELECT 1;');
      final prods = await dbV4.select(dbV4.products).get();
      expect(prods, isEmpty);
    } finally {
      await dbV4.close();
    }
  });

  test('migration from v3 to v4 succeeds on disk file', () async {
    final file = File('${tempDir.path}/v3.sqlite');
    final rawDb3 = NativeDatabase(file);
    final dbV3 = _V3Db(rawDb3);
    await dbV3.customStatement('SELECT 1;');
    await dbV3.close();

    final rawDb4 = NativeDatabase(file);
    final dbV4 = AppDatabase(rawDb4);
    try {
      await dbV4.customStatement('SELECT 1;');
      final prods = await dbV4.select(dbV4.products).get();
      expect(prods, isEmpty);
    } finally {
      await dbV4.close();
    }
  });

  test(
    'interrupted migration with partially added columns succeeds on retry',
    () async {
      final file = File('${tempDir.path}/partial.sqlite');
      // Start with v1 DB
      final rawDb1 = NativeDatabase(file);
      final dbV1 = _V1Db(rawDb1);
      await dbV1.customStatement('SELECT 1;');
      // Simulate partial migration failure: some columns added manually while user_version is still 1
      await dbV1.customStatement(
        'ALTER TABLE products ADD COLUMN sync_id TEXT;',
      );
      await dbV1.customStatement('ALTER TABLE sales ADD COLUMN sync_id TEXT;');
      await dbV1.close();

      // Now open with AppDatabase (v6) - should safely handle the pre-existing columns
      final rawDb4 = NativeDatabase(file);
      final dbV4 = AppDatabase(rawDb4);
      try {
        await dbV4.customStatement('SELECT 1;');
        final prods = await dbV4.select(dbV4.products).get();
        expect(prods, isEmpty);
      } finally {
        await dbV4.close();
      }
    },
  );

  test('migration from v5 with populated data converts PKs, FKs, and sale_edits JSON to UUIDs', () async {
    final file = File('${tempDir.path}/v5_data.sqlite');
    final rawDb5 = NativeDatabase(file);
    final dbV5 = _V5Db(rawDb5);

    const existingProdUuid = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
    final ts = DateTime(2026, 12, 1, 10, 0).millisecondsSinceEpoch ~/ 1000;

    await dbV5.customStatement('''
        INSERT INTO products (id, sync_id, name, default_price_centavos, capital_centavos, sort_order, archived)
        VALUES (10, '$existingProdUuid', 'Cardava', 3000, 1800, 0, 0);
        INSERT INTO restock_purchases (id, date, amount_centavos, note)
        VALUES (20, $ts, 36000, 'Morning restock');
        INSERT INTO stock_batches (id, product_id, date, initial_grams, remaining_grams, cost_per_kg_centavos, total_cost_centavos, restock_purchase_id)
        VALUES (30, 10, $ts, 20000, 18000, 1800, 36000, 20);
        INSERT INTO capital_history (id, product_id, old_centavos, new_centavos, changed_at)
        VALUES (40, 10, 2000, 1800, $ts);
        INSERT INTO sales (id, created_at, exact_total_centavos, charged_centavos, paid_centavos, change_centavos, voided, edit_count)
        VALUES (50, $ts, 6000, 6000, 6000, 0, 0, 1);
        INSERT INTO sale_items (id, sale_id, product_id, product_name_snapshot, grams, price_per_kg_centavos, capital_per_kg_centavos)
        VALUES (60, 50, 10, 'Cardava', 2000, 3000, 1800);
        INSERT INTO expenses (id, date, type, amount_centavos, product_id, grams, capital_per_kg_centavos)
        VALUES (70, $ts, 'spoilage', 1800, 10, 1000, 1800);
        INSERT INTO payouts (id, date, to_parents_centavos, salary_centavos, reserve_centavos, locked)
        VALUES (80, $ts, 5400, 200, 400, 1);
        INSERT INTO settings (id, salary_mode, salary_percent_basis_points, fixed_daily_salary_centavos)
        VALUES (1, 'percent', 3000, 0);
      ''');

    final beforeJson = jsonEncode({
      'id': 50,
      'charged_centavos': 3000,
      'lines': [
        {
          'id': 60,
          'product_id': 10,
          'grams': 1000,
          'capital_per_kg_centavos': 1800,
        },
      ],
    });
    final afterJson = jsonEncode({
      'id': 50,
      'charged_centavos': 6000,
      'lines': [
        {
          'id': 60,
          'product_id': 10,
          'grams': 2000,
          'capital_per_kg_centavos': 1800,
        },
      ],
    });
    await dbV5.customStatement(
      'INSERT INTO sale_edits (id, sale_id, edited_at, before_json, after_json, reason) VALUES (?, ?, ?, ?, ?, ?);',
      [90, 50, ts, beforeJson, afterJson, 'Added 1kg'],
    );
    await dbV5.close();

    final rawDb6 = NativeDatabase(file);
    final dbV6 = AppDatabase(rawDb6);
    try {
      expect(dbV6.schemaVersion, equals(6));
      final products = await dbV6.select(dbV6.products).get();
      final restocks = await dbV6.select(dbV6.restockPurchases).get();
      final batches = await dbV6.select(dbV6.stockBatches).get();
      final capHist = await dbV6.select(dbV6.capitalHistory).get();
      final sales = await dbV6.select(dbV6.sales).get();
      final items = await dbV6.select(dbV6.saleItems).get();
      final edits = await dbV6.select(dbV6.saleEdits).get();
      final expenses = await dbV6.select(dbV6.expenses).get();
      final payouts = await dbV6.select(dbV6.payouts).get();
      final settingsList = await dbV6.select(dbV6.settings).get();

      expect(products.single.id, equals(existingProdUuid));
      expect(batches.single.productId, equals(existingProdUuid));
      expect(batches.single.restockPurchaseId, equals(restocks.single.id));
      expect(capHist.single.productId, equals(existingProdUuid));
      expect(items.single.saleId, equals(sales.single.id));
      expect(items.single.productId, equals(existingProdUuid));
      expect(expenses.single.productId, equals(existingProdUuid));
      expect(payouts.single.locked, isTrue);
      expect(settingsList.single.salaryPercentBasisPoints, equals(3000));

      // Verify sale_edits JSON remapped integer IDs to matching UUIDs
      expect(edits.single.saleId, equals(sales.single.id));
      final decodedAfter =
          jsonDecode(edits.single.afterJson) as Map<String, dynamic>;
      expect(decodedAfter['id'], equals(sales.single.id));
      final line = (decodedAfter['lines'] as List).single as Map;
      expect(line['id'], equals(items.single.id));
      expect(line['product_id'], equals(existingProdUuid));
      expect(line['grams'], equals(2000));
    } finally {
      await dbV6.close();
    }
  });
}

const _v1Sql = '''
  CREATE TABLE products (
    id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL,
    default_price_centavos INTEGER NOT NULL,
    capital_centavos INTEGER NOT NULL,
    sort_order INTEGER NOT NULL DEFAULT 0,
    archived INTEGER NOT NULL DEFAULT 0
  );
  CREATE TABLE capital_history (
    id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    product_id INTEGER NOT NULL,
    old_centavos INTEGER NOT NULL,
    new_centavos INTEGER NOT NULL,
    changed_at INTEGER NOT NULL
  );
  CREATE TABLE sales (
    id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    created_at INTEGER NOT NULL,
    exact_total_centavos INTEGER NOT NULL,
    charged_centavos INTEGER NOT NULL,
    paid_centavos INTEGER NOT NULL,
    change_centavos INTEGER NOT NULL,
    voided INTEGER NOT NULL DEFAULT 0
  );
  CREATE TABLE sale_items (
    id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    sale_id INTEGER NOT NULL,
    product_id INTEGER NOT NULL,
    product_name_snapshot TEXT NOT NULL,
    grams INTEGER NOT NULL,
    price_per_kg_centavos INTEGER NOT NULL,
    capital_per_kg_centavos INTEGER NOT NULL
  );
  CREATE TABLE expenses (
    id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    date INTEGER NOT NULL,
    type TEXT NOT NULL,
    amount_centavos INTEGER NOT NULL,
    note TEXT,
    product_id INTEGER,
    grams INTEGER,
    capital_per_kg_centavos INTEGER
  );
  CREATE TABLE restock_purchases (
    id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    date INTEGER NOT NULL,
    amount_centavos INTEGER NOT NULL,
    note TEXT
  );
  CREATE TABLE payouts (
    id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    date INTEGER NOT NULL,
    to_parents_centavos INTEGER NOT NULL,
    salary_centavos INTEGER NOT NULL,
    reserve_centavos INTEGER NOT NULL,
    locked INTEGER NOT NULL DEFAULT 0
  );
  CREATE TABLE settings (
    id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    salary_mode TEXT NOT NULL DEFAULT 'percent',
    salary_percent_basis_points INTEGER NOT NULL DEFAULT 3000,
    fixed_daily_salary_centavos INTEGER NOT NULL DEFAULT 0
  );
''';

const _v2Sql = '''
  ALTER TABLE sales ADD COLUMN edited_at INTEGER;
  ALTER TABLE sales ADD COLUMN edit_count INTEGER NOT NULL DEFAULT 0;
  CREATE TABLE sale_edits (
    id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    sale_id INTEGER NOT NULL,
    edited_at INTEGER NOT NULL,
    before_json TEXT NOT NULL,
    after_json TEXT NOT NULL,
    reason TEXT
  );
''';

const _v3Sql = '''
  ALTER TABLE products ADD COLUMN image_path TEXT;
''';

class _V1Db extends GeneratedDatabase {
  _V1Db(super.executor);
  @override
  int get schemaVersion => 1;
  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await customStatement(_v1Sql);
    },
  );
  @override
  List<DatabaseSchemaEntity> get allSchemaEntities => [];
  @override
  Iterable<TableInfo> get allTables => [];
}

class _V2Db extends GeneratedDatabase {
  _V2Db(super.executor);
  @override
  int get schemaVersion => 2;
  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await customStatement(_v1Sql);
      await customStatement(_v2Sql);
    },
  );
  @override
  List<DatabaseSchemaEntity> get allSchemaEntities => [];
  @override
  Iterable<TableInfo> get allTables => [];
}

class _V3Db extends GeneratedDatabase {
  _V3Db(super.executor);
  @override
  int get schemaVersion => 3;
  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await customStatement(_v1Sql);
      await customStatement(_v2Sql);
      await customStatement(_v3Sql);
      await customStatement(_v4Sql);
    },
  );
  @override
  List<DatabaseSchemaEntity> get allSchemaEntities => [];
  @override
  Iterable<TableInfo> get allTables => [];
}

const _v4Sql = '''
  ALTER TABLE products ADD COLUMN sync_id TEXT;
  ALTER TABLE products ADD COLUMN updated_at INTEGER;
  ALTER TABLE products ADD COLUMN deleted_at INTEGER;
  ALTER TABLE capital_history ADD COLUMN sync_id TEXT;
  ALTER TABLE capital_history ADD COLUMN updated_at INTEGER;
  ALTER TABLE sales ADD COLUMN sync_id TEXT;
  ALTER TABLE sales ADD COLUMN updated_at INTEGER;
  ALTER TABLE sales ADD COLUMN deleted_at INTEGER;
  ALTER TABLE sale_items ADD COLUMN sync_id TEXT;
  ALTER TABLE sale_items ADD COLUMN updated_at INTEGER;
  ALTER TABLE sale_items ADD COLUMN deleted_at INTEGER;
  ALTER TABLE sale_edits ADD COLUMN sync_id TEXT;
  ALTER TABLE expenses ADD COLUMN sync_id TEXT;
  ALTER TABLE expenses ADD COLUMN updated_at INTEGER;
  ALTER TABLE expenses ADD COLUMN deleted_at INTEGER;
  ALTER TABLE restock_purchases ADD COLUMN sync_id TEXT;
  ALTER TABLE restock_purchases ADD COLUMN updated_at INTEGER;
  ALTER TABLE restock_purchases ADD COLUMN deleted_at INTEGER;
  ALTER TABLE payouts ADD COLUMN sync_id TEXT;
  ALTER TABLE payouts ADD COLUMN updated_at INTEGER;
  ALTER TABLE payouts ADD COLUMN deleted_at INTEGER;
  ALTER TABLE settings ADD COLUMN sync_id TEXT;
  ALTER TABLE settings ADD COLUMN updated_at INTEGER;
  CREATE TABLE outbox_items (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    entity_type TEXT NOT NULL,
    entity_sync_id TEXT NOT NULL,
    action TEXT NOT NULL,
    payload_json TEXT NOT NULL,
    created_at INTEGER NOT NULL
  );
  CREATE TABLE sync_states (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    last_synced_at INTEGER,
    last_sync_status TEXT,
    last_error_message TEXT
  );
''';

const _v5Sql = '''
  CREATE TABLE stock_batches (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    sync_id TEXT,
    product_id INTEGER NOT NULL,
    date INTEGER NOT NULL,
    initial_grams INTEGER NOT NULL,
    remaining_grams INTEGER NOT NULL,
    cost_per_kg_centavos INTEGER NOT NULL,
    total_cost_centavos INTEGER NOT NULL,
    supplier_note TEXT,
    restock_purchase_id INTEGER,
    updated_at INTEGER,
    deleted_at INTEGER
  );
''';

class _V4Db extends GeneratedDatabase {
  _V4Db(super.executor);
  @override
  int get schemaVersion => 4;
  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await customStatement(_v1Sql);
      await customStatement(_v2Sql);
      await customStatement(_v3Sql);
      await customStatement(_v4Sql);
    },
  );
  @override
  List<DatabaseSchemaEntity> get allSchemaEntities => [];
  @override
  Iterable<TableInfo> get allTables => [];
}

class _V5Db extends GeneratedDatabase {
  _V5Db(super.executor);
  @override
  int get schemaVersion => 5;
  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await customStatement(_v1Sql);
      await customStatement(_v2Sql);
      await customStatement(_v3Sql);
      await customStatement(_v4Sql);
      await customStatement(_v5Sql);
    },
  );
  @override
  List<DatabaseSchemaEntity> get allSchemaEntities => [];
  @override
  Iterable<TableInfo> get allTables => [];
}
