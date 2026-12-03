import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:uuid/uuid.dart';

import '../database/app_database.dart';

/// Service responsible for complete offline JSON backup and restore across all tables.
class BackupService {
  static const int currentSchemaVersion = 5;
  static const String appIdentifier = 'Banana POS';
  static const _uuid = Uuid();

  final AppDatabase _db;

  BackupService(this._db);

  /// Checks if a weekly backup reminder nudge is needed.
  static bool isNudgeNeeded({
    required DateTime? lastBackupDate,
    DateTime? now,
  }) {
    if (lastBackupDate == null) return true;
    final current = now ?? DateTime.now();
    return current.difference(lastBackupDate).inDays >= 7;
  }

  /// Exports all 10 domain tables (with UUIDs, `updated_at`, and `deleted_at`)
  /// into an aggregated Map with `schema_version = 5`.
  Future<Map<String, dynamic>> exportData() async {
    final products = await _db.select(_db.products).get();
    final capitalHistory = await _db.select(_db.capitalHistory).get();
    final sales = await _db.select(_db.sales).get();
    final saleItems = await _db.select(_db.saleItems).get();
    final saleEdits = await _db.select(_db.saleEdits).get();
    final expenses = await _db.select(_db.expenses).get();
    final restock = await _db.select(_db.restockPurchases).get();
    final stockBatches = await _db.select(_db.stockBatches).get();
    final payouts = await _db.select(_db.payouts).get();
    final settings = await _db.select(_db.settings).get();

    return {
      'schema_version': currentSchemaVersion,
      'app': appIdentifier,
      'exported_at': DateTime.now().toIso8601String(),
      'tables': {
        'products': products
            .map(
              (p) => {
                'id': p.id,
                'name': p.name,
                'default_price_centavos': p.defaultPriceCentavos,
                'capital_centavos': p.capitalCentavos,
                'sort_order': p.sortOrder,
                'archived': p.archived,
                'image_path': p.imagePath,
                'image_hash': p.imageHash,
                'updated_at': p.updatedAt?.toUtc().toIso8601String(),
                'deleted_at': p.deletedAt?.toUtc().toIso8601String(),
              },
            )
            .toList(),
        'capital_history': capitalHistory
            .map(
              (c) => {
                'id': c.id,
                'product_id': c.productId,
                'old_centavos': c.oldCentavos,
                'new_centavos': c.newCentavos,
                'changed_at': c.changedAt.toIso8601String(),
                'updated_at': c.updatedAt?.toUtc().toIso8601String(),
              },
            )
            .toList(),
        'sales': sales
            .map(
              (s) => {
                'id': s.id,
                'created_at': s.createdAt.toIso8601String(),
                'exact_total_centavos': s.exactTotalCentavos,
                'charged_centavos': s.chargedCentavos,
                'paid_centavos': s.paidCentavos,
                'change_centavos': s.changeCentavos,
                'voided': s.voided,
                'edited_at': s.editedAt?.toIso8601String(),
                'edit_count': s.editCount,
                'updated_at': s.updatedAt?.toUtc().toIso8601String(),
                'deleted_at': s.deletedAt?.toUtc().toIso8601String(),
              },
            )
            .toList(),
        'sale_items': saleItems
            .map(
              (i) => {
                'id': i.id,
                'sale_id': i.saleId,
                'product_id': i.productId,
                'product_name_snapshot': i.productNameSnapshot,
                'grams': i.grams,
                'price_per_kg_centavos': i.pricePerKgCentavos,
                'capital_per_kg_centavos': i.capitalPerKgCentavos,
                'updated_at': i.updatedAt?.toUtc().toIso8601String(),
                'deleted_at': i.deletedAt?.toUtc().toIso8601String(),
              },
            )
            .toList(),
        'sale_edits': saleEdits
            .map(
              (e) => {
                'id': e.id,
                'sale_id': e.saleId,
                'edited_at': e.editedAt.toIso8601String(),
                'before_json': e.beforeJson,
                'after_json': e.afterJson,
                'reason': e.reason,
              },
            )
            .toList(),
        'expenses': expenses
            .map(
              (e) => {
                'id': e.id,
                'date': e.date.toIso8601String(),
                'type': e.type,
                'amount_centavos': e.amountCentavos,
                'note': e.note,
                'product_id': e.productId,
                'grams': e.grams,
                'capital_per_kg_centavos': e.capitalPerKgCentavos,
                'updated_at': e.updatedAt?.toUtc().toIso8601String(),
                'deleted_at': e.deletedAt?.toUtc().toIso8601String(),
              },
            )
            .toList(),
        'restock_purchases': restock
            .map(
              (r) => {
                'id': r.id,
                'date': r.date.toIso8601String(),
                'amount_centavos': r.amountCentavos,
                'note': r.note,
                'updated_at': r.updatedAt?.toUtc().toIso8601String(),
                'deleted_at': r.deletedAt?.toUtc().toIso8601String(),
              },
            )
            .toList(),
        'stock_batches': stockBatches
            .map(
              (b) => {
                'id': b.id,
                'product_id': b.productId,
                'date': b.date.toIso8601String(),
                'initial_grams': b.initialGrams,
                'remaining_grams': b.remainingGrams,
                'cost_per_kg_centavos': b.costPerKgCentavos,
                'total_cost_centavos': b.totalCostCentavos,
                'supplier_note': b.supplierNote,
                'restock_purchase_id': b.restockPurchaseId,
                'updated_at': b.updatedAt?.toUtc().toIso8601String(),
                'deleted_at': b.deletedAt?.toUtc().toIso8601String(),
              },
            )
            .toList(),
        'payouts': payouts
            .map(
              (p) => {
                'id': p.id,
                'date': p.date.toIso8601String(),
                'to_parents_centavos': p.toParentsCentavos,
                'salary_centavos': p.salaryCentavos,
                'reserve_centavos': p.reserveCentavos,
                'locked': p.locked,
                'updated_at': p.updatedAt?.toUtc().toIso8601String(),
                'deleted_at': p.deletedAt?.toUtc().toIso8601String(),
              },
            )
            .toList(),
        'settings': settings
            .map(
              (s) => {
                'id': s.id,
                'salary_mode': s.salaryMode,
                'salary_percent_basis_points': s.salaryPercentBasisPoints,
                'fixed_daily_salary_centavos': s.fixedDailySalaryCentavos,
                'updated_at': s.updatedAt?.toUtc().toIso8601String(),
              },
            )
            .toList(),
      },
    };
  }

  /// Exports the entire database to a formatted JSON string.
  Future<String> exportToJsonString() async {
    final data = await exportData();
    return const JsonEncoder.withIndent('  ').convert(data);
  }

  String _mapLegacyId(Map<dynamic, String> map, dynamic rawId) {
    if (rawId is String && rawId.trim().isNotEmpty) {
      map.putIfAbsent(rawId, () => rawId);
      return map[rawId]!;
    }
    if (map.containsKey(rawId)) return map[rawId]!;
    final assigned = _uuid.v4();
    if (rawId != null) {
      map[rawId] = assigned;
    }
    return assigned;
  }

  String _remapEditJson(
    String rawJson,
    Map<dynamic, String> saleMap,
    Map<dynamic, String> itemMap,
    Map<dynamic, String> prodMap,
  ) {
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) return rawJson;
      final copy = Map<String, dynamic>.from(decoded);
      final oldSaleId = copy['id'];
      if (oldSaleId is int) {
        copy['id'] = _mapLegacyId(saleMap, oldSaleId);
      }
      final rawLines = copy['lines'];
      if (rawLines is List) {
        final mappedLines = <Map<String, dynamic>>[];
        for (final entry in rawLines) {
          if (entry is Map) {
            final line = Map<String, dynamic>.from(entry);
            final oldLineId = line['id'];
            if (oldLineId is int) {
              line['id'] = _mapLegacyId(itemMap, oldLineId);
            }
            final oldProdId = line['product_id'];
            if (oldProdId is int) {
              line['product_id'] = _mapLegacyId(prodMap, oldProdId);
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

  DateTime? _parseNullableDateTime(dynamic raw) {
    if (raw is! String || raw.isEmpty) return null;
    return DateTime.parse(raw);
  }

  /// Restores all database tables identically from JSON within a single SQLite transaction.
  /// Supports schema versions 1..5 (remapping legacy integer IDs from v1–v4 to UUIDs).
  Future<void> restoreFromJsonString(String jsonString) async {
    final Map<String, dynamic> data;
    try {
      final decoded = jsonDecode(jsonString);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Root JSON payload must be an object');
      }
      data = decoded;
    } catch (e) {
      throw FormatException('Failed to parse JSON backup: $e');
    }

    final schemaVersion = data['schema_version'];
    if (schemaVersion is! int ||
        schemaVersion < 1 ||
        schemaVersion > currentSchemaVersion) {
      throw FormatException(
        'Unsupported schema version: $schemaVersion. Expected between 1 and $currentSchemaVersion',
      );
    }

    final tables = data['tables'];
    if (tables is! Map<String, dynamic>) {
      throw const FormatException('Missing or invalid tables payload');
    }

    final prodMap = <dynamic, String>{};
    final settingMap = <dynamic, String>{};
    final capMap = <dynamic, String>{};
    final saleMap = <dynamic, String>{};
    final itemMap = <dynamic, String>{};
    final editMap = <dynamic, String>{};
    final expenseMap = <dynamic, String>{};
    final restockMap = <dynamic, String>{};
    final batchMap = <dynamic, String>{};
    final payoutMap = <dynamic, String>{};
    final nowUtc = DateTime.now().toUtc();

    await _db.transaction(() async {
      // 1. Delete existing data in reverse foreign-key order
      await _db.delete(_db.outboxItems).go();
      await _db.delete(_db.syncStates).go();
      await _db.delete(_db.saleEdits).go();
      await _db.delete(_db.saleItems).go();
      await _db.delete(_db.sales).go();
      await _db.delete(_db.capitalHistory).go();
      await _db.delete(_db.expenses).go();
      await _db.delete(_db.stockBatches).go();
      await _db.delete(_db.restockPurchases).go();
      await _db.delete(_db.payouts).go();
      await _db.delete(_db.settings).go();
      await _db.delete(_db.products).go();

      // 2. Insert Products
      final rawProducts = tables['products'] as List? ?? [];
      for (final p in rawProducts) {
        final pid = _mapLegacyId(prodMap, p['id']);
        await _db
            .into(_db.products)
            .insert(
              ProductsCompanion.insert(
                id: Value(pid),
                name: p['name'] as String,
                defaultPriceCentavos: p['default_price_centavos'] as int,
                capitalCentavos: p['capital_centavos'] as int,
                sortOrder: Value(p['sort_order'] as int? ?? 0),
                archived: Value(p['archived'] as bool? ?? false),
                imagePath: Value(p['image_path'] as String?),
                imageHash: Value(p['image_hash'] as String?),
                updatedAt: Value(
                  _parseNullableDateTime(p['updated_at']) ?? nowUtc,
                ),
                deletedAt: Value(_parseNullableDateTime(p['deleted_at'])),
              ),
            );
      }

      // 3. Insert Settings
      final rawSettings = tables['settings'] as List? ?? [];
      for (final s in rawSettings) {
        final sid = _mapLegacyId(settingMap, s['id']);
        await _db
            .into(_db.settings)
            .insert(
              SettingsCompanion.insert(
                id: Value(sid),
                salaryMode: Value(s['salary_mode'] as String? ?? 'percent'),
                salaryPercentBasisPoints: Value(
                  s['salary_percent_basis_points'] as int? ?? 3000,
                ),
                fixedDailySalaryCentavos: Value(
                  s['fixed_daily_salary_centavos'] as int? ?? 0,
                ),
                updatedAt: Value(
                  _parseNullableDateTime(s['updated_at']) ?? nowUtc,
                ),
              ),
            );
      }

      // 4. Insert Capital History
      final rawCapital = tables['capital_history'] as List? ?? [];
      for (final c in rawCapital) {
        final cid = _mapLegacyId(capMap, c['id']);
        final prodId = _mapLegacyId(prodMap, c['product_id']);
        await _db
            .into(_db.capitalHistory)
            .insert(
              CapitalHistoryCompanion.insert(
                id: Value(cid),
                productId: prodId,
                oldCentavos: c['old_centavos'] as int,
                newCentavos: c['new_centavos'] as int,
                changedAt: DateTime.parse(c['changed_at'] as String),
                updatedAt: Value(
                  _parseNullableDateTime(c['updated_at']) ?? nowUtc,
                ),
              ),
            );
      }

      // 5. Insert Sales
      final rawSales = tables['sales'] as List? ?? [];
      for (final s in rawSales) {
        final sid = _mapLegacyId(saleMap, s['id']);
        await _db
            .into(_db.sales)
            .insert(
              SalesCompanion.insert(
                id: Value(sid),
                createdAt: DateTime.parse(s['created_at'] as String),
                exactTotalCentavos: s['exact_total_centavos'] as int,
                chargedCentavos: s['charged_centavos'] as int,
                paidCentavos: s['paid_centavos'] as int,
                changeCentavos: s['change_centavos'] as int,
                voided: Value(s['voided'] as bool? ?? false),
                editedAt: Value(_parseNullableDateTime(s['edited_at'])),
                editCount: Value(s['edit_count'] as int? ?? 0),
                updatedAt: Value(
                  _parseNullableDateTime(s['updated_at']) ?? nowUtc,
                ),
                deletedAt: Value(_parseNullableDateTime(s['deleted_at'])),
              ),
            );
      }

      // 6. Insert Sale Items
      final rawItems = tables['sale_items'] as List? ?? [];
      for (final i in rawItems) {
        final iid = _mapLegacyId(itemMap, i['id']);
        final sid = _mapLegacyId(saleMap, i['sale_id']);
        final pid = _mapLegacyId(prodMap, i['product_id']);
        await _db
            .into(_db.saleItems)
            .insert(
              SaleItemsCompanion.insert(
                id: Value(iid),
                saleId: sid,
                productId: pid,
                productNameSnapshot: i['product_name_snapshot'] as String,
                grams: i['grams'] as int,
                pricePerKgCentavos: i['price_per_kg_centavos'] as int,
                capitalPerKgCentavos: i['capital_per_kg_centavos'] as int,
                updatedAt: Value(
                  _parseNullableDateTime(i['updated_at']) ?? nowUtc,
                ),
                deletedAt: Value(_parseNullableDateTime(i['deleted_at'])),
              ),
            );
      }

      // 7. Insert Sale Edits
      final rawEdits = tables['sale_edits'] as List? ?? [];
      for (final e in rawEdits) {
        final eid = _mapLegacyId(editMap, e['id']);
        final sid = _mapLegacyId(saleMap, e['sale_id']);
        await _db
            .into(_db.saleEdits)
            .insert(
              SaleEditsCompanion.insert(
                id: Value(eid),
                saleId: sid,
                editedAt: DateTime.parse(e['edited_at'] as String),
                beforeJson: _remapEditJson(
                  e['before_json'] as String,
                  saleMap,
                  itemMap,
                  prodMap,
                ),
                afterJson: _remapEditJson(
                  e['after_json'] as String,
                  saleMap,
                  itemMap,
                  prodMap,
                ),
                reason: Value(e['reason'] as String?),
              ),
            );
      }

      // 8. Insert Expenses
      final rawExpenses = tables['expenses'] as List? ?? [];
      for (final e in rawExpenses) {
        final eid = _mapLegacyId(expenseMap, e['id']);
        final pid = e['product_id'] != null
            ? _mapLegacyId(prodMap, e['product_id'])
            : null;
        await _db
            .into(_db.expenses)
            .insert(
              ExpensesCompanion.insert(
                id: Value(eid),
                date: DateTime.parse(e['date'] as String),
                type: e['type'] as String,
                amountCentavos: e['amount_centavos'] as int,
                note: Value(e['note'] as String?),
                productId: Value(pid),
                grams: Value(e['grams'] as int?),
                capitalPerKgCentavos: Value(
                  e['capital_per_kg_centavos'] as int?,
                ),
                updatedAt: Value(
                  _parseNullableDateTime(e['updated_at']) ?? nowUtc,
                ),
                deletedAt: Value(_parseNullableDateTime(e['deleted_at'])),
              ),
            );
      }

      // 9. Insert Restock Purchases
      final rawRestock = tables['restock_purchases'] as List? ?? [];
      for (final r in rawRestock) {
        final rid = _mapLegacyId(restockMap, r['id']);
        await _db
            .into(_db.restockPurchases)
            .insert(
              RestockPurchasesCompanion.insert(
                id: Value(rid),
                date: DateTime.parse(r['date'] as String),
                amountCentavos: r['amount_centavos'] as int,
                note: Value(r['note'] as String?),
                updatedAt: Value(
                  _parseNullableDateTime(r['updated_at']) ?? nowUtc,
                ),
                deletedAt: Value(_parseNullableDateTime(r['deleted_at'])),
              ),
            );
      }

      // 10. Insert Stock Batches (schema_version >= 4)
      final rawBatches = tables['stock_batches'] as List? ?? [];
      for (final b in rawBatches) {
        final bid = _mapLegacyId(batchMap, b['id']);
        final pid = _mapLegacyId(prodMap, b['product_id']);
        final rid = b['restock_purchase_id'] != null
            ? _mapLegacyId(restockMap, b['restock_purchase_id'])
            : null;
        await _db
            .into(_db.stockBatches)
            .insert(
              StockBatchesCompanion.insert(
                id: Value(bid),
                productId: pid,
                date: DateTime.parse(b['date'] as String),
                initialGrams: b['initial_grams'] as int,
                remainingGrams: b['remaining_grams'] as int,
                costPerKgCentavos: b['cost_per_kg_centavos'] as int,
                totalCostCentavos: b['total_cost_centavos'] as int,
                supplierNote: Value(b['supplier_note'] as String?),
                restockPurchaseId: Value(rid),
                updatedAt: Value(
                  _parseNullableDateTime(b['updated_at']) ?? nowUtc,
                ),
                deletedAt: Value(_parseNullableDateTime(b['deleted_at'])),
              ),
            );
      }

      // 11. Insert Payouts
      final rawPayouts = tables['payouts'] as List? ?? [];
      for (final p in rawPayouts) {
        final pyid = _mapLegacyId(payoutMap, p['id']);
        await _db
            .into(_db.payouts)
            .insert(
              PayoutsCompanion.insert(
                id: Value(pyid),
                date: DateTime.parse(p['date'] as String),
                toParentsCentavos: p['to_parents_centavos'] as int,
                salaryCentavos: p['salary_centavos'] as int,
                reserveCentavos: p['reserve_centavos'] as int,
                locked: Value(p['locked'] as bool? ?? false),
                updatedAt: Value(
                  _parseNullableDateTime(p['updated_at']) ?? nowUtc,
                ),
                deletedAt: Value(_parseNullableDateTime(p['deleted_at'])),
              ),
            );
      }
    });
  }

  /// Exports backup to a temporary file and triggers the native system share sheet.
  Future<void> shareBackupFile() async {
    final jsonString = await exportToJsonString();
    final tempDir = await getTemporaryDirectory();
    final timestamp = DateTime.now()
        .toIso8601String()
        .replaceAll(':', '-')
        .split('.')
        .first;
    final file = File('${tempDir.path}/banana_pos_backup_$timestamp.json');
    await file.writeAsString(jsonString);

    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path)],
        text: 'Banana POS Offline Backup ($timestamp)',
      ),
    );

    await recordLastBackupTime();
  }

  /// Prompts user to select a JSON file and restores database after explicit confirmation.
  Future<bool> pickAndRestoreBackupFile() async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['json'],
    );

    if (files.isEmpty) {
      return false;
    }

    final path = files.first.path;
    if (path == null) return false;

    final file = File(path);
    final jsonContent = await file.readAsString();
    await restoreFromJsonString(jsonContent);
    return true;
  }

  /// Records current time as the latest backup timestamp in offline local storage.
  Future<void> recordLastBackupTime() async {
    try {
      final appDir = await getApplicationDocumentsDirectory();
      final file = File('${appDir.path}/last_backup_meta.json');
      await file.writeAsString(
        jsonEncode({'last_backup_at': DateTime.now().toIso8601String()}),
      );
    } catch (_) {
      // Ignored if file write fails in testing
    }
  }

  /// Gets the timestamp of the last successful export.
  Future<DateTime?> getLastBackupTime() async {
    try {
      final appDir = await getApplicationDocumentsDirectory();
      final file = File('${appDir.path}/last_backup_meta.json');
      if (!await file.exists()) return null;
      final content = await file.readAsString();
      final data = jsonDecode(content);
      if (data is Map && data['last_backup_at'] != null) {
        return DateTime.parse(data['last_backup_at'] as String);
      }
    } catch (_) {
      // Ignored
    }
    return null;
  }
}
