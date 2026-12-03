import 'package:drift/drift.dart' hide isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pos/data/database/app_database.dart';
import 'package:pos/data/repositories/expense_repository.dart';
import 'package:pos/data/repositories/product_repository.dart';
import 'package:pos/data/repositories/restock_repository.dart';
import 'package:pos/data/repositories/sale_repository.dart';
import 'package:pos/data/repositories/stock_batch_repository.dart';
import 'package:pos/domain/models/weight.dart';

void main() {
  late AppDatabase db;
  late StockBatchRepository batchRepo;
  late ProductRepository productRepo;
  late RestockRepository restockRepo;
  late SaleRepository saleRepo;
  late ExpenseRepository expenseRepo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    batchRepo = StockBatchRepository(db);
    productRepo = ProductRepository(db);
    restockRepo = RestockRepository(db);
    saleRepo = SaleRepository(db);
    expenseRepo = ExpenseRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  Future<Product> productNamed(String name) async {
    final active = await productRepo.getActiveProducts();
    return active.firstWhere((p) => p.name == name);
  }

  group('StockBatchRepository & Weighted-Average Integration Tests', () {
    test('adding mixed-price batches updates weighted-average capital, capital_history, and linked restock_purchases', () async {
      final now = DateTime(2026, 12, 3, 9, 0);
      var cardava = await productNamed('Cardava');

      // Batch 1: 20 kg Cardava @ P16.00/kg = P320.00
      final b1 = await batchRepo.addBatch(
        productId: cardava.id,
        date: now,
        initialGrams: 20000,
        costPerKgCentavos: 1600,
        supplierNote: 'Supplier A',
      );
      expect(b1.totalCostCentavos, 32000);
      expect(b1.restockPurchaseId, isNotNull);

      cardava = (await productRepo.getProductById(cardava.id))!;
      expect(cardava.capitalCentavos, 1600);

      // Batch 2: 80 kg Cardava @ P15.00/kg = P1,200.00 (using totalCostCentavos input)
      final b2 = await batchRepo.addBatch(
        productId: cardava.id,
        date: now,
        initialGrams: 80000,
        totalCostCentavos: 120000,
        supplierNote: 'Supplier B',
      );
      expect(b2.costPerKgCentavos, 1500);
      expect(b2.totalCostCentavos, 120000);

      // Weighted average = (32,000 + 120,000) / 100 kg = P15.20/kg (1520 centavos)
      cardava = (await productRepo.getProductById(cardava.id))!;
      expect(cardava.capitalCentavos, 1520);

      // Linked RestockPurchases total = P1,520.00 (152000)
      final totalRestock = await restockRepo.getTotalRestockSpendCentavos();
      expect(totalRestock, 152000);

      // CapitalHistory logged 2000->1600 and 1600->1520
      final history = await productRepo.getCapitalHistory(cardava.id);
      expect(history.length, 2);
      expect(history.first.newCentavos, 1520);
    });

    test(
      'sale depletes batches proportionally and void restores them',
      () async {
        final now = DateTime(2026, 12, 3, 10, 0);
        final cardava = await productNamed('Cardava');

        final b1 = await batchRepo.addBatch(
          productId: cardava.id,
          date: now,
          initialGrams: 20000,
          costPerKgCentavos: 1600,
        );
        final b2 = await batchRepo.addBatch(
          productId: cardava.id,
          date: now,
          initialGrams: 80000,
          costPerKgCentavos: 1500,
        );

        // Sell 10 kg Cardava at weighted-average capital P15.20/kg
        final saleResult = await saleRepo.completeSale(
          lines: [
            SaleLineInput(
              productId: cardava.id,
              productName: 'Cardava',
              weight: Weight.fromGrams(10000),
              pricePerKgCentavos: 3000,
              capitalPerKgCentavos: 1520,
            ),
          ],
          chargedCentavos: 30000,
          paidCentavos: 30000,
          createdAt: now,
        );

        final batchesAfterSale = await batchRepo.getBatchesForProduct(
          cardava.id,
        );
        final afterB1 = batchesAfterSale.firstWhere((b) => b.id == b1.id);
        final afterB2 = batchesAfterSale.firstWhere((b) => b.id == b2.id);
        expect(afterB1.remainingGrams, 18000);
        expect(afterB2.remainingGrams, 72000);

        // Weighted avg remains P15.20/kg
        expect(
          (await productRepo.getProductById(cardava.id))!.capitalCentavos,
          1520,
        );

        // Voiding the sale restores grams proportionally
        await saleRepo.voidSale(saleResult.sale.id);
        final batchesAfterVoid = await batchRepo.getBatchesForProduct(
          cardava.id,
        );
        expect(
          batchesAfterVoid.firstWhere((b) => b.id == b1.id).remainingGrams,
          20000,
        );
        expect(
          batchesAfterVoid.firstWhere((b) => b.id == b2.id).remainingGrams,
          80000,
        );
      },
    );

    test('editing a sale adjusts batch remaining grams by net delta and handles product swap', () async {
      final now = DateTime(2026, 12, 3, 11, 0);
      final cardava = await productNamed('Cardava');
      final binanggay = await productNamed('Binanggay');

      await batchRepo.addBatch(
        productId: cardava.id,
        date: now,
        initialGrams: 20000,
        costPerKgCentavos: 1600,
      );
      await batchRepo.addBatch(
        productId: binanggay.id,
        date: now,
        initialGrams: 10000,
        costPerKgCentavos: 2400,
      );

      final sale = await saleRepo.completeSale(
        lines: [
          SaleLineInput(
            productId: cardava.id,
            productName: 'Cardava',
            weight: Weight.fromGrams(5000),
            pricePerKgCentavos: 3000,
            capitalPerKgCentavos: 1600,
          ),
        ],
        chargedCentavos: 15000,
        paidCentavos: 15000,
        createdAt: now,
      );

      expect(
        (await batchRepo.getBatchesForProduct(cardava.id)).first.remainingGrams,
        15000,
      );

      // Edit sale: swap Cardava -> Binanggay (3 kg)
      await saleRepo.editSale(
        saleId: sale.sale.id,
        newLines: [
          SaleLineInput(
            originalItemId: sale.items.first.id,
            productId: binanggay.id,
            productName: 'Binanggay',
            weight: Weight.fromGrams(3000),
            pricePerKgCentavos: 3500,
            capitalPerKgCentavos: 2400,
          ),
        ],
        chargedCentavos: 10500,
        paidCentavos: 10500,
      );

      expect(
        (await batchRepo.getBatchesForProduct(cardava.id)).first.remainingGrams,
        20000,
      );
      expect(
        (await batchRepo.getBatchesForProduct(binanggay.id))
            .first
            .remainingGrams,
        7000,
      );
    });

    test('spoilage expense deducts from active batches and deleting spoilage restores them', () async {
      final now = DateTime(2026, 12, 3, 12, 0);
      final cardava = await productNamed('Cardava');

      await batchRepo.addBatch(
        productId: cardava.id,
        date: now,
        initialGrams: 10000,
        costPerKgCentavos: 1600,
      );

      final expId = await expenseRepo.addSpoilageExpense(
        date: now,
        productId: cardava.id,
        grams: 2000,
        capitalPerKgCentavos: 1600,
      );

      expect(
        (await batchRepo.getBatchesForProduct(cardava.id)).first.remainingGrams,
        8000,
      );

      await expenseRepo.deleteExpense(expId);
      expect(
        (await batchRepo.getBatchesForProduct(cardava.id)).first.remainingGrams,
        10000,
      );
    });

    test('depleted batches are ignored once empty and new batch starts fresh', () async {
      final now = DateTime(2026, 12, 3, 13, 0);
      final cardava = await productNamed('Cardava');

      await batchRepo.addBatch(
        productId: cardava.id,
        date: now,
        initialGrams: 10000,
        costPerKgCentavos: 1600,
      );

      // Sell 12 kg (> 10 kg tracked) — clamps batch to 0 g and succeeds cleanly
      await saleRepo.completeSale(
        lines: [
          SaleLineInput(
            productId: cardava.id,
            productName: 'Cardava',
            weight: Weight.fromGrams(12000),
            pricePerKgCentavos: 3000,
            capitalPerKgCentavos: 1600,
          ),
        ],
        chargedCentavos: 36000,
        paidCentavos: 36000,
        createdAt: now,
      );

      expect(
        (await batchRepo.getBatchesForProduct(cardava.id)).first.remainingGrams,
        0,
      );

      // Add fresh 50 kg @ P14.00/kg -> weighted average resets cleanly to 1400
      await batchRepo.addBatch(
        productId: cardava.id,
        date: now,
        initialGrams: 50000,
        costPerKgCentavos: 1400,
      );
      expect(
        (await productRepo.getProductById(cardava.id))!.capitalCentavos,
        1400,
      );
    });

    test('deleting a batch soft-deletes linked restock purchase, recomputes capital, and blocks on locked day', () async {
      final date = DateTime(2026, 12, 3, 9, 0);
      final cardava = await productNamed('Cardava');

      final b1 = await batchRepo.addBatch(
        productId: cardava.id,
        date: date,
        initialGrams: 20000,
        costPerKgCentavos: 1600,
      );
      final b2 = await batchRepo.addBatch(
        productId: cardava.id,
        date: date,
        initialGrams: 80000,
        costPerKgCentavos: 1500,
      );

      expect(
        (await productRepo.getProductById(cardava.id))!.capitalCentavos,
        1520,
      );

      // Delete b1 -> remaining active batch is only b2 (P15.00/kg)
      await batchRepo.deleteBatch(b1.id);
      expect(
        (await productRepo.getProductById(cardava.id))!.capitalCentavos,
        1500,
      );
      expect(await restockRepo.getTotalRestockSpendCentavos(), 120000);

      // Soft-delete tombstone preserved in DB + enqueued in outbox
      final tombstone = await (db.select(
        db.stockBatches,
      )..where((b) => b.id.equals(b1.id))).getSingle();
      expect(tombstone.deletedAt, isNotNull);

      // Lock day
      await db
          .into(db.payouts)
          .insert(
            PayoutsCompanion.insert(
              date: DateTime(date.year, date.month, date.day),
              toParentsCentavos: 10000,
              salaryCentavos: 2000,
              reserveCentavos: 1000,
              locked: const Value(true),
            ),
          );

      await expectLater(
        batchRepo.deleteBatch(b2.id),
        throwsA(isA<StateError>()),
      );

      // Deleting linked restock purchase also blocks on locked day, and once unlocked cleans up batch
      await (db.update(db.payouts))
          .write(const PayoutsCompanion(locked: Value(false)));
      await restockRepo.deleteRestockPurchase(b2.restockPurchaseId!);
      expect(await batchRepo.getBatchesForProduct(cardava.id), isEmpty);
      expect(await restockRepo.getTotalRestockSpendCentavos(), 0);
    });

    test(
      'product with stock batches is soft-archived instead of hard-deleted',
      () async {
        final now = DateTime(2026, 12, 3, 9, 0);
        final cardava = await productNamed('Cardava');
        await batchRepo.addBatch(
          productId: cardava.id,
          date: now,
          initialGrams: 10000,
          costPerKgCentavos: 1600,
        );

        expect(await productRepo.hasSalesOrExpenses(cardava.id), isTrue);
        final hardDeleted = await productRepo.deleteProduct(cardava.id);
        expect(hardDeleted, isFalse);
        expect(
          (await productRepo.getProductById(cardava.id))!.archived,
          isTrue,
        );
      },
    );

    test('updating a batch adjusts remainingGrams, updates linked restock purchase, recomputes weighted avg, and blocks when locked', () async {
      final date = DateTime(2026, 12, 3, 9, 0);
      final cardava = await productNamed('Cardava');

      final b1 = await batchRepo.addBatch(
        productId: cardava.id,
        date: date,
        initialGrams: 20000,
        costPerKgCentavos: 1600,
        supplierNote: 'Supplier A',
      );
      await batchRepo.addBatch(
        productId: cardava.id,
        date: date,
        initialGrams: 80000,
        costPerKgCentavos: 1500,
      );

      // Sell 5 kg so b1 is partially consumed (consumed = 1,000 g, remaining = 19,000 g)
      await saleRepo.completeSale(
        lines: [
          SaleLineInput(
            productId: cardava.id,
            productName: 'Cardava',
            weight: Weight.fromGrams(5000),
            pricePerKgCentavos: 3000,
            capitalPerKgCentavos: 1520,
          ),
        ],
        chargedCentavos: 15000,
        paidCentavos: 15000,
        createdAt: date,
      );

      // Edit b1: change from 20 kg @ P16 -> 30 kg @ P17
      // Consumed was 1 kg, so remaining becomes 30 - 1 = 29 kg
      final updated = await batchRepo.updateBatch(
        id: b1.id,
        initialGrams: 30000,
        costPerKgCentavos: 1700,
        supplierNote: 'Supplier A Revised',
      );
      expect(updated.initialGrams, 30000);
      expect(updated.remainingGrams, 29000);
      expect(updated.costPerKgCentavos, 1700);
      expect(updated.totalCostCentavos, 51000);
      expect(updated.supplierNote, 'Supplier A Revised');

      // Linked RestockPurchase updated from P320 -> P510 (total restock = 51,000 + 120,000 = 171,000)
      expect(await restockRepo.getTotalRestockSpendCentavos(), 171000);

      // Weighted avg across 29 kg @ P17 (49,300) + 76 kg @ P15 (114,000) = 163,300 / 105 kg = 1555
      expect(
        (await productRepo.getProductById(cardava.id))!.capitalCentavos,
        1555,
      );

      // Lookup by restockPurchaseId works
      final byRestock = await batchRepo.getBatchByRestockPurchaseId(
        b1.restockPurchaseId!,
      );
      expect(byRestock?.id, b1.id);

      // Locked day blocks updateBatch
      await db
          .into(db.payouts)
          .insert(
            PayoutsCompanion.insert(
              date: DateTime(date.year, date.month, date.day),
              toParentsCentavos: 10000,
              salaryCentavos: 2000,
              reserveCentavos: 1000,
              locked: const Value(true),
            ),
          );
      await expectLater(
        batchRepo.updateBatch(
          id: b1.id,
          initialGrams: 25000,
          costPerKgCentavos: 1600,
        ),
        throwsA(isA<StateError>()),
      );
    });
  });
}
