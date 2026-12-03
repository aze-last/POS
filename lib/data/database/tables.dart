import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

const _tableUuid = Uuid();

String newRowUuid() => _tableUuid.v4();

/// Products sold by the kilo.
///
/// Archive products, never hard-delete synced rows (old sales stay intact).
class Products extends Table {
  TextColumn get id => text().clientDefault(newRowUuid)();
  TextColumn get name => text()();
  IntColumn get defaultPriceCentavos => integer()();
  IntColumn get capitalCentavos => integer()();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  BoolColumn get archived => boolean().withDefault(const Constant(false))();
  TextColumn get imagePath => text().nullable()();
  TextColumn get imageHash => text().nullable()();
  DateTimeColumn get updatedAt => dateTime().nullable()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// History of capital cost changes per product (immutable append-only).
class CapitalHistory extends Table {
  TextColumn get id => text().clientDefault(newRowUuid)();
  TextColumn get productId => text().references(Products, #id)();
  IntColumn get oldCentavos => integer()();
  IntColumn get newCentavos => integer()();
  DateTimeColumn get changedAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Purchases made to restock produce funded by parents.
class RestockPurchases extends Table {
  TextColumn get id => text().clientDefault(newRowUuid)();
  DateTimeColumn get date => dateTime()();
  IntColumn get amountCentavos => integer()();
  TextColumn get note => text().nullable()();
  DateTimeColumn get updatedAt => dateTime().nullable()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Supplier stock batches per banana variety for weighted-average capital costing.
class StockBatches extends Table {
  TextColumn get id => text().clientDefault(newRowUuid)();
  TextColumn get productId => text().references(Products, #id)();
  DateTimeColumn get date => dateTime()();
  IntColumn get initialGrams => integer()();
  IntColumn get remainingGrams => integer()();
  IntColumn get costPerKgCentavos => integer()();
  IntColumn get totalCostCentavos => integer()();
  TextColumn get supplierNote => text().nullable()();
  TextColumn get restockPurchaseId =>
      text().nullable().references(RestockPurchases, #id)();
  DateTimeColumn get updatedAt => dateTime().nullable()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Completed sales transactions.
class Sales extends Table {
  TextColumn get id => text().clientDefault(newRowUuid)();
  DateTimeColumn get createdAt => dateTime()();
  IntColumn get exactTotalCentavos => integer()();
  IntColumn get chargedCentavos => integer()();
  IntColumn get paidCentavos => integer()();
  IntColumn get changeCentavos => integer()();
  BoolColumn get voided => boolean().withDefault(const Constant(false))();
  DateTimeColumn get editedAt => dateTime().nullable()();
  IntColumn get editCount => integer().withDefault(const Constant(0))();
  DateTimeColumn get updatedAt => dateTime().nullable()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Itemized lines within a sale.
///
/// Every sale item SNAPSHOTS product name, price, and capital at sale time.
/// Past profit is never recomputed from current capital.
class SaleItems extends Table {
  TextColumn get id => text().clientDefault(newRowUuid)();
  TextColumn get saleId => text().references(Sales, #id)();
  TextColumn get productId => text().references(Products, #id)();
  TextColumn get productNameSnapshot => text()();
  IntColumn get grams => integer()();
  IntColumn get pricePerKgCentavos => integer()();
  IntColumn get capitalPerKgCentavos => integer()();
  DateTimeColumn get updatedAt => dateTime().nullable()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Audit log of modifications made to sales.
///
/// An immutable, append-only ledger recording full before and after JSON
/// snapshots (in integer centavos and grams) whenever a sale is edited.
class SaleEdits extends Table {
  TextColumn get id => text().clientDefault(newRowUuid)();
  TextColumn get saleId => text().references(Sales, #id)();
  DateTimeColumn get editedAt => dateTime()();
  TextColumn get beforeJson => text()();
  TextColumn get afterJson => text()();
  TextColumn get reason => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Daily expenses and losses.
///
/// Types: transport | spoilage | other.
/// Spoilage snapshots product_id, grams, and capital_per_kg_centavos.
class Expenses extends Table {
  TextColumn get id => text().clientDefault(newRowUuid)();
  DateTimeColumn get date => dateTime()();
  TextColumn get type => text()(); // transport | spoilage | other
  IntColumn get amountCentavos => integer()();
  TextColumn get note => text().nullable()();
  TextColumn get productId => text().nullable().references(Products, #id)();
  IntColumn get grams => integer().nullable()();
  IntColumn get capitalPerKgCentavos => integer().nullable()();
  DateTimeColumn get updatedAt => dateTime().nullable()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Daily payout settlement records.
class Payouts extends Table {
  TextColumn get id => text().clientDefault(newRowUuid)();
  DateTimeColumn get date => dateTime()();
  IntColumn get toParentsCentavos => integer()();
  IntColumn get salaryCentavos => integer()();
  IntColumn get reserveCentavos => integer()();
  BoolColumn get locked => boolean().withDefault(const Constant(false))();
  DateTimeColumn get updatedAt => dateTime().nullable()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Global application and payout configuration settings.
class Settings extends Table {
  TextColumn get id => text().clientDefault(newRowUuid)();
  TextColumn get salaryMode =>
      text().withDefault(const Constant('percent'))(); // percent | fixed
  IntColumn get salaryPercentBasisPoints =>
      integer().withDefault(const Constant(3000))(); // 30% = 3000 bps
  IntColumn get fixedDailySalaryCentavos =>
      integer().withDefault(const Constant(0))();
  DateTimeColumn get updatedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Local transactional outbox queue for mutations pending push to Laravel API.
class OutboxItems extends Table {
  TextColumn get id => text().clientDefault(newRowUuid)();
  TextColumn get clientMutationId => text().clientDefault(newRowUuid)();
  TextColumn get entityType => text()();
  TextColumn get entityId => text()();
  TextColumn get op => text()(); // 'upsert' | 'delete'
  TextColumn get payloadJson => text()();
  DateTimeColumn get baseUpdatedAt => dateTime().nullable()();
  TextColumn get status =>
      text().withDefault(const Constant('pending'))(); // pending | failed
  IntColumn get attemptCount => integer().withDefault(const Constant(0))();
  TextColumn get lastError => text().nullable()();
  DateTimeColumn get nextRetryAt => dateTime().nullable()();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Metadata tracking Laravel API sync cursor, server instance, and status.
class SyncStates extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get lastServerSeq => integer().withDefault(const Constant(0))();
  TextColumn get serverInstanceId => text().nullable()();
  DateTimeColumn get lastSyncedAt => dateTime().nullable()();
  TextColumn get lastSyncStatus =>
      text().nullable()(); // 'idle', 'syncing', 'success', 'error', 'relink'
  TextColumn get lastErrorMessage => text().nullable()();
  BoolColumn get needsServerRelink =>
      boolean().withDefault(const Constant(false))();
}
