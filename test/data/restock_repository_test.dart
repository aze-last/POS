import 'package:drift/drift.dart' hide isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pos/data/database/app_database.dart';
import 'package:pos/data/repositories/expense_repository.dart';
import 'package:pos/data/repositories/restock_repository.dart';
import 'package:pos/data/repositories/sale_repository.dart';
import 'package:pos/domain/models/weight.dart';

void main() {
  late AppDatabase db;
  late RestockRepository repository;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repository = RestockRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  group('RestockRepository & Parents Balance Ledger Tests', () {
    test('adds restock purchases and calculates total restock spend', () async {
      await repository.addRestockPurchase(
        date: DateTime(2026, 11, 10),
        amountCentavos: 500000, // P5,000.00
        note: 'Wholesale batch from Davao farmer',
      );

      await repository.addRestockPurchase(
        date: DateTime(2026, 11, 12),
        amountCentavos: 300000, // P3,000.00
        note: 'Binanggay crates',
      );

      final purchases = await repository.getAllRestockPurchases();
      expect(purchases.length, 2);
      expect(purchases.first.amountCentavos, 300000); // newest first

      final totalSpend = await repository.getTotalRestockSpendCentavos();
      expect(totalSpend, 800000); // P8,000.00
    });

    test(
      'calculates total returned to parents from locked payouts only',
      () async {
        // Locked payout (returned to parents)
        await db
            .into(db.payouts)
            .insert(
              PayoutsCompanion.insert(
                date: DateTime(2026, 11, 10),
                toParentsCentavos: 350000, // P3,500.00
                salaryCentavos: 50000,
                reserveCentavos: 20000,
                locked: const Value(true),
              ),
            );

        // Another locked payout
        await db
            .into(db.payouts)
            .insert(
              PayoutsCompanion.insert(
                date: DateTime(2026, 11, 11),
                toParentsCentavos: 200000, // P2,000.00
                salaryCentavos: 40000,
                reserveCentavos: 10000,
                locked: const Value(true),
              ),
            );

        // Unlocked payout (draft / reopened) - MUST NOT be counted as returned yet!
        await db
            .into(db.payouts)
            .insert(
              PayoutsCompanion.insert(
                date: DateTime(2026, 11, 12),
                toParentsCentavos: 150000,
                salaryCentavos: 30000,
                reserveCentavos: 5000,
                locked: const Value(false),
              ),
            );

        final totalReturned = await repository
            .getTotalReturnedToParentsCentavos();
        expect(totalReturned, 550000); // 350,000 + 200,000 = P5,500.00
      },
    );

    test(
      'computes running ledger balance: restock spend minus returned',
      () async {
        // Restock: P10,000.00
        await repository.addRestockPurchase(
          date: DateTime(2026, 11, 10),
          amountCentavos: 1000000,
        );

        // Returned: P6,000.00
        await db
            .into(db.payouts)
            .insert(
              PayoutsCompanion.insert(
                date: DateTime(2026, 11, 11),
                toParentsCentavos: 600000,
                salaryCentavos: 100000,
                reserveCentavos: 50000,
                locked: const Value(true),
              ),
            );

        final ledger = await repository.getParentsBalanceLedger();
        expect(ledger.totalRestockSpendCentavos, 1000000);
        expect(ledger.totalReturnedToParentsCentavos, 600000);
        expect(
          ledger.outstandingBalanceCentavos,
          400000,
        ); // P4,000.00 owed to parents
      },
    );

    test('deletes restock purchase', () async {
      final date = DateTime(2026, 11, 10);
      final id = await repository.addRestockPurchase(
        date: date,
        amountCentavos: 100000,
      );

      expect((await repository.getAllRestockPurchases()).length, 1);

      // Lock the day
      await db
          .into(db.payouts)
          .insert(
            PayoutsCompanion.insert(
              date: date,
              toParentsCentavos: 50000,
              salaryCentavos: 10000,
              reserveCentavos: 5000,
              locked: const Value(true),
            ),
          );

      // Attempting to delete on locked day throws StateError
      await expectLater(
        repository.deleteRestockPurchase(id),
        throwsA(isA<StateError>()),
      );

      // Unlock the day
      await (db.update(db.payouts)..where((p) => p.date.equals(date))).write(
        const PayoutsCompanion(locked: Value(false)),
      );

      // Now deletion succeeds
      await repository.deleteRestockPurchase(id);
      expect((await repository.getAllRestockPurchases()).isEmpty, isTrue);
    });

    test(
      'updates restock purchase amount and note and blocks when day is locked',
      () async {
        final date = DateTime(2026, 11, 10);
        final id = await repository.addRestockPurchase(
          date: date,
          amountCentavos: 100000,
          note: 'Initial note',
        );

        await repository.updateRestockPurchase(
          id: id,
          amountCentavos: 150000,
          note: 'Updated note',
        );

        final items = await repository.getAllRestockPurchases();
        expect(items.single.amountCentavos, 150000);
        expect(items.single.note, 'Updated note');

        // Lock day
        await db
            .into(db.payouts)
            .insert(
              PayoutsCompanion.insert(
                date: date,
                toParentsCentavos: 50000,
                salaryCentavos: 10000,
                reserveCentavos: 5000,
                locked: const Value(true),
              ),
            );

        await expectLater(
          repository.updateRestockPurchase(id: id, amountCentavos: 200000),
          throwsA(isA<StateError>()),
        );
      },
    );

    test('computes all-time and date-range restock recovery summary excluding voided sales', () async {
      final saleRepo = SaleRepository(db);
      final expenseRepo = ExpenseRepository(db);
      final cardava = (await db.getAllActiveProducts()).first;

      final day1 = DateTime(2026, 11, 10, 10, 0);
      final day2 = DateTime(2026, 11, 12, 11, 0);

      // Restock P5,000 on day1, P2,000 on day2
      await repository.addRestockPurchase(date: day1, amountCentavos: 500000);
      await repository.addRestockPurchase(date: day2, amountCentavos: 200000);

      // Sale 1 on day1: 2000g @ P30 (P60.00 = 6000), capital P18/kg (3600)
      await saleRepo.completeSale(
        lines: [
          SaleLineInput(
            productId: cardava.id,
            productName: 'Cardava',
            weight: Weight.fromGrams(2000),
            pricePerKgCentavos: 3000,
            capitalPerKgCentavos: 1800,
          ),
        ],
        chargedCentavos: 6000,
        paidCentavos: 6000,
        createdAt: day1,
      );

      // Voided sale on day2: must be excluded!
      final voidedSale = await saleRepo.completeSale(
        lines: [
          SaleLineInput(
            productId: cardava.id,
            productName: 'Cardava',
            weight: Weight.fromGrams(5000),
            pricePerKgCentavos: 3000,
            capitalPerKgCentavos: 1800,
          ),
        ],
        chargedCentavos: 15000,
        paidCentavos: 15000,
        createdAt: day2,
      );
      await saleRepo.voidSale(voidedSale.sale.id);

      // Active sale on day2: 10000g @ P60 (P600.00 = 60000), capital P35/kg (35000)
      await saleRepo.completeSale(
        lines: [
          SaleLineInput(
            productId: cardava.id,
            productName: 'Cardava',
            weight: Weight.fromGrams(10000),
            pricePerKgCentavos: 6000,
            capitalPerKgCentavos: 3500,
          ),
        ],
        chargedCentavos: 60000,
        paidCentavos: 60000,
        createdAt: day2,
      );

      // Expenses: day1 transport P10.00 (1000), day2 spoilage 1000g @ P20 (2000)
      await expenseRepo.addGeneralExpense(
        date: day1,
        type: 'transport',
        amountCentavos: 1000,
      );
      await expenseRepo.addSpoilageExpense(
        date: day2,
        productId: cardava.id,
        grams: 1000,
        capitalPerKgCentavos: 2000,
      );

      // All-time check:
      // Restock = 700,000; Sales = 66,000; CapitalSold = 38,600; Spoilage = 2,000; Other = 1,000
      // CashAfterExpenses = 65,000; NetGain = 66,000 - 38,600 - 2,000 - 1,000 = 24,400
      final allTime = await repository.getRestockRecoverySummary();
      expect(allTime.restockCapitalCentavos, 700000);
      expect(allTime.salesCentavos, 66000);
      expect(allTime.capitalSoldCentavos, 38600);
      expect(allTime.spoilageCentavos, 2000);
      expect(allTime.otherExpensesCentavos, 1000);
      expect(allTime.cashAfterExpensesCentavos, 65000);
      expect(allTime.netGainCentavos, 24400);
      expect(allTime.isRecovered, isFalse);

      // Range check (day2 only):
      final day2Only = await repository.getRestockRecoverySummary(
        startDate: DateTime(2026, 11, 12),
        endDate: DateTime(2026, 11, 12),
      );
      expect(day2Only.restockCapitalCentavos, 200000);
      expect(day2Only.salesCentavos, 60000);
      expect(day2Only.capitalSoldCentavos, 35000);
      expect(day2Only.spoilageCentavos, 2000);
      expect(day2Only.otherExpensesCentavos, 0);
      expect(day2Only.netGainCentavos, 23000);
    });
  });
}
