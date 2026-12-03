import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pos/data/database/app_database.dart';
import 'package:pos/data/repositories/expense_repository.dart';
import 'package:pos/data/repositories/restock_repository.dart';
import 'package:pos/data/repositories/sale_repository.dart';
import 'package:pos/domain/models/weight.dart';
import 'package:pos/presentation/providers/database_provider.dart';
import 'package:pos/presentation/screens/summary/daily_summary_screen.dart';

void main() {
  late AppDatabase db;
  late SaleRepository saleRepo;
  late ExpenseRepository expenseRepo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    saleRepo = SaleRepository(db);
    expenseRepo = ExpenseRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  Widget buildTestWidget() {
    return ProviderScope(
      overrides: [databaseProvider.overrideWithValue(db)],
      child: const MaterialApp(home: DailySummaryScreen()),
    );
  }

  Future<void> cleanUpWidget(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 50));
  }

  group('DailySummaryScreen & Payout Section Widget Tests', () {
    testWidgets(
      'renders daily summary with live volume and 8-step payout settlement',
      (tester) async {
        final now = DateTime.now();
        final cardava = (await db.getAllActiveProducts()).first;

        // Sale 1: Cardava 2000g @ P30.00/kg (Value 6000, Capital 3600; Profit 2400)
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
          createdAt: now,
        );

        // Expense: Spoilage 1000g Cardava @ 1800 = 1800 centavos (P18.00)
        await expenseRepo.addSpoilageExpense(
          date: now,
          productId: cardava.id,
          grams: 1000,
          capitalPerKgCentavos: 1800,
        );

        // Expense: Transport P10.00 (1000 centavos)
        await expenseRepo.addGeneralExpense(
          date: now,
          type: 'transport',
          amountCentavos: 1000,
        );

        // Math:
        // Sales: P60.00
        // Capital sold: P36.00
        // Gross profit: P24.00
        // Spoilage: P18.00
        // Other: P10.00
        // Net profit: 24.00 - 18.00 - 10.00 = -P4.00 (Loss!)
        // Suggested to parents: 36.00 + 18.00 = P54.00
        // Suggested salary: 0 (net profit < 0)
        // Reserve: 60.00 - 54.00 - 0 - 10.00 = -P4.00 (Shortfall!)

        await tester.pumpWidget(buildTestWidget());
        await tester.pumpAndSettle();

        // Check Gains vs Capital hero card at the top
        expect(find.text('GAINS VS CAPITAL'), findsOneWidget);
        expect(find.text('CAPITAL SOLD'), findsOneWidget);
        expect(find.text('NET GAIN'), findsOneWidget);
        expect(find.text('P60.00'), findsWidgets);
        expect(find.text('P36.00'), findsWidgets);
        expect(find.text('P24.00'), findsWidgets);
        expect(find.text('-P4.00'), findsWidgets);

        // Restock Capital Recovery card is shown
        expect(find.text('RESTOCK CAPITAL RECOVERY'), findsOneWidget);

        // Volume sold
        expect(find.text('VOLUME SOLD BY VARIETY'), findsOneWidget);
        expect(find.text('Cardava'), findsWidgets);
        expect(find.text('2.000 kg'), findsOneWidget);

        // Parents' Payout & Salary section starts collapsed at the bottom
        expect(find.text("Parents' Payout & Salary"), findsOneWidget);
        expect(find.text('Daily Payout Settlement'), findsNothing);

        // Expand collapsed Payout section
        await tester.scrollUntilVisible(
          find.text("Parents' Payout & Salary"),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text("Parents' Payout & Salary"));
        await tester.pumpAndSettle();

        expect(find.text('Daily Payout Settlement'), findsOneWidget);
        expect(find.text('RESERVE SHORTFALL'), findsOneWidget);

        await cleanUpWidget(tester);
      },
    );

    testWidgets('locks payout on Mark as Paid Out and allows Reopening', (
      tester,
    ) async {
      final now = DateTime.now();
      final cardava = (await db.getAllActiveProducts()).first;

      await saleRepo.completeSale(
        lines: [
          SaleLineInput(
            productId: cardava.id,
            productName: 'Cardava',
            weight: Weight.fromGrams(1000),
            pricePerKgCentavos: 3000,
            capitalPerKgCentavos: 1800,
          ),
        ],
        chargedCentavos: 3000,
        paidCentavos: 3000,
        createdAt: now,
      );

      await tester.pumpWidget(buildTestWidget());
      await tester.pumpAndSettle();

      // Scroll down to collapsed Parents' Payout & Salary section and expand it
      await tester.scrollUntilVisible(
        find.text("Parents' Payout & Salary"),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text("Parents' Payout & Salary"));
      await tester.pumpAndSettle();

      // Scroll down to Mark as Paid Out & Lock Day
      await tester.scrollUntilVisible(
        find.text('Mark as Paid Out & Lock Day'),
        300,
        scrollable: find.byType(Scrollable).first,
      );

      final lockButton = find.text('Mark as Paid Out & Lock Day');
      expect(lockButton, findsOneWidget);

      // Tap Lock Day
      await tester.tap(lockButton);
      await tester.pumpAndSettle();

      // Dialog appears
      expect(find.text('Lock Day Payout?'), findsOneWidget);
      await tester.tap(find.text('Confirm & Lock'));
      await tester.pumpAndSettle();

      // Day is locked! Button is now Reopen Day Payout
      final reopenButton = find.text('Reopen Day Payout');
      expect(reopenButton, findsOneWidget);

      // Reopen Day
      await tester.tap(reopenButton);
      await tester.pumpAndSettle();

      expect(find.text('Reopen Day Payout?'), findsOneWidget);
      await tester.tap(find.widgetWithText(ElevatedButton, 'Reopen Day'));
      await tester.pumpAndSettle();

      // Unlocked!
      expect(lockButton, findsOneWidget);

      await cleanUpWidget(tester);
    });

    testWidgets(
      'displays edited sales count and reopened payout warning banner with saved vs suggested amounts',
      (tester) async {
        final now = DateTime.now();
        final cardava = (await db.getAllActiveProducts()).first;

        final saleResult = await saleRepo.completeSale(
          lines: [
            SaleLineInput(
              productId: cardava.id,
              productName: 'Cardava',
              weight: Weight.fromGrams(1000),
              pricePerKgCentavos: 3000,
              capitalPerKgCentavos: 1800,
            ),
          ],
          chargedCentavos: 3000,
          paidCentavos: 3000,
          createdAt: now,
        );

        // Lock the day with initial payout
        await db
            .into(db.payouts)
            .insert(
              PayoutsCompanion.insert(
                date: DateTime(now.year, now.month, now.day),
                toParentsCentavos: 1800,
                salaryCentavos: 600,
                reserveCentavos: 600,
                locked: const Value(true),
              ),
            );

        // Reopen the day
        await saleRepo.reopenDay(now);

        // Edit the sale (e.g. increase weight to 2000g, charged 5000)
        await saleRepo.editSale(
          saleId: saleResult.sale.id,
          newLines: [
            SaleLineInput(
              originalItemId: saleResult.items.single.id,
              productId: cardava.id,
              productName: 'Cardava',
              weight: Weight.fromGrams(2000),
              pricePerKgCentavos: 2500,
              capitalPerKgCentavos: 1800,
            ),
          ],
          chargedCentavos: 5000,
          paidCentavos: 5000,
          reason: 'Customer added 1kg',
        );

        await tester.pumpWidget(buildTestWidget());
        await tester.pumpAndSettle();

        // Verify "1 sale edited today" counter is displayed
        expect(find.text('1 sale edited today'), findsOneWidget);

        // Verify reopened payout banner is displayed
        expect(
          find.text(
            'Sales changed since this day was paid out. Review the payout before marking it again.',
          ),
          findsOneWidget,
        );
        expect(find.text('PREVIOUSLY SAVED'), findsOneWidget);
        expect(find.text('NEW SUGGESTED'), findsOneWidget);

        await cleanUpWidget(tester);
      },
    );

    testWidgets(
      'switches to Weekly View and displays Gains vs Capital at top with collapsed Payout Summary at bottom',
      (tester) async {
        final now = DateTime.now();
        final restockRepo = RestockRepository(db);
        final cardava = (await db.getAllActiveProducts()).first;

        await restockRepo.addRestockPurchase(
          date: now,
          amountCentavos: 10000, // P100.00 restock
        );

        // Add a sale for today
        await saleRepo.completeSale(
          lines: [
            SaleLineInput(
              productId: cardava.id,
              productName: 'Cardava',
              weight: Weight.fromGrams(1000),
              pricePerKgCentavos: 5000,
              capitalPerKgCentavos: 3000,
            ),
          ],
          chargedCentavos: 5000, // P50.00
          paidCentavos: 5000,
          createdAt: now,
        );

        await tester.pumpWidget(buildTestWidget());
        await tester.pumpAndSettle();

        // Find Weekly segmented button and tap it
        final weeklySegment = find.text('Weekly');
        expect(weeklySegment, findsOneWidget);
        await tester.tap(weeklySegment);
        await tester.pumpAndSettle();

        // Verify Weekly Summary title and Gains vs Capital highlight KPI cards appear
        expect(find.text('Weekly Summary'), findsOneWidget);
        expect(find.text('NET GAIN VS CAPITAL'), findsOneWidget);
        expect(find.text('WEEKLY SALES'), findsOneWidget);
        expect(find.text('RESTOCK CAPITAL VS SALES'), findsOneWidget);
        expect(find.text('WEEKLY FINANCIAL CONSOLIDATION'), findsOneWidget);
        expect(find.text('DAY-BY-DAY BREAKDOWN (MON–SUN)'), findsOneWidget);

        // Parents' Payout & Salary Summary starts collapsed
        expect(find.text("Parents' Payout & Salary Summary"), findsOneWidget);
        expect(find.text('TOTAL TO PARENTS'), findsNothing);
        expect(find.text('MY TOTAL SALARY'), findsNothing);

        // Expand collapsed section
        await tester.scrollUntilVisible(
          find.text("Parents' Payout & Salary Summary"),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text("Parents' Payout & Salary Summary"));
        await tester.pumpAndSettle();

        expect(find.text('TOTAL TO PARENTS'), findsOneWidget);
        expect(find.text('MY TOTAL SALARY'), findsOneWidget);

        await cleanUpWidget(tester);
      },
    );
  });
}
