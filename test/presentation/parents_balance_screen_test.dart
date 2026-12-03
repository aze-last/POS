import 'package:drift/drift.dart' hide isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pos/data/database/app_database.dart';
import 'package:pos/data/repositories/restock_repository.dart';
import 'package:pos/presentation/providers/database_provider.dart';
import 'package:pos/presentation/screens/parents/parents_balance_screen.dart';

void main() {
  late AppDatabase db;
  late RestockRepository restockRepo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    restockRepo = RestockRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  Widget buildTestWidget() {
    return ProviderScope(
      overrides: [databaseProvider.overrideWithValue(db)],
      child: const MaterialApp(home: ParentsBalanceScreen()),
    );
  }

  Future<void> cleanUpWidget(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 50));
  }

  group('ParentsBalanceScreen Widget Tests', () {
    testWidgets('renders balance ledger and adds restock purchase', (
      tester,
    ) async {
      // Locked payout (returned to parents P2,000.00)
      await db
          .into(db.payouts)
          .insert(
            PayoutsCompanion.insert(
              date: DateTime(2026, 11, 10),
              toParentsCentavos: 200000,
              salaryCentavos: 50000,
              reserveCentavos: 10000,
              locked: const Value(true),
            ),
          );

      // Existing restock purchase P5,000.00
      await restockRepo.addRestockPurchase(
        date: DateTime(2026, 11, 10),
        amountCentavos: 500000,
        note: 'Davao shipment',
      );

      // Outstanding balance: 5,000 - 2,000 = P3,000.00
      await tester.pumpWidget(buildTestWidget());
      await tester.pumpAndSettle();

      expect(find.text("Parents' Balance Ledger"), findsOneWidget);
      expect(find.text('OUTSTANDING BALANCE OWED'), findsOneWidget);
      expect(find.text('P3,000.00'), findsOneWidget);
      expect(
        find.text('P5,000.00'),
        findsWidgets,
      ); // restock spend and entry row
      expect(find.text('P2,000.00'), findsOneWidget); // returned

      // Add another restock purchase: P1,000.00
      await tester.tap(find.text('Add Restock Purchase'));
      await tester.pumpAndSettle();

      expect(find.text('Add Restock Purchase'), findsWidgets);
      await tester.tap(find.text('P1000'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Save Purchase'));
      await tester.pumpAndSettle();

      // Now outstanding balance = 6,000 - 2,000 = P4,000.00
      expect(find.text('P4,000.00'), findsOneWidget);
      expect(find.text('P6,000.00'), findsWidgets);

      await cleanUpWidget(tester);
    });

    testWidgets('deletes restock purchase with confirmation', (tester) async {
      await restockRepo.addRestockPurchase(
        date: DateTime.now(),
        amountCentavos: 250000,
        note: 'Binanggay crate',
      );

      await tester.pumpWidget(buildTestWidget());
      await tester.pumpAndSettle();

      await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
      await tester.pumpAndSettle();
      expect(find.text('P2,500.00'), findsWidgets);

      // Tap delete
      await tester.tap(find.byIcon(Icons.delete_outline));
      await tester.pumpAndSettle();

      expect(find.text('Delete Restock Purchase?'), findsOneWidget);
      await tester.tap(find.widgetWithText(ElevatedButton, 'Delete'));
      await tester.pumpAndSettle();

      expect(find.text('P0.00'), findsWidgets);

      await cleanUpWidget(tester);
    });

    testWidgets(
      'displays restock recovery card and capital-first weekly overview navigating to weekly summary',
      (tester) async {
        await tester.pumpWidget(buildTestWidget());
        await tester.pumpAndSettle();

        // Verify Restock Capital Recovery card is rendered
        expect(find.text('RESTOCK CAPITAL RECOVERY'), findsOneWidget);

        // Scroll to and verify weekly overview card emphasizes Capital Sold & Net Gain
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -300));
        await tester.pumpAndSettle();
        expect(find.text('CAPITAL SOLD THIS WEEK'), findsOneWidget);
        expect(find.text('NET GAIN THIS WEEK'), findsOneWidget);
        expect(find.text('View Full Weekly Breakdown'), findsOneWidget);

        // Tap "View Full Weekly Breakdown"
        await tester.tap(find.text('View Full Weekly Breakdown'));
        await tester.pumpAndSettle();

        // Should now be on Weekly Summary screen
        expect(find.text('Weekly Summary'), findsOneWidget);
        expect(find.text('NET GAIN VS CAPITAL'), findsOneWidget);
        expect(find.text('WEEKLY SALES'), findsOneWidget);

        await cleanUpWidget(tester);
      },
    );

    testWidgets(
      'adds supplier variety batch via Total Paid mode and auto-records Restock Capital',
      (tester) async {
        await tester.pumpWidget(buildTestWidget());
        await tester.pumpAndSettle();

        await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Add Variety Batch'));
        await tester.pumpAndSettle();

        await tester.enterText(find.byKey(const Key('batch_kg_field')), '20');
        await tester.tap(find.text('Total Paid'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('batch_cost_field')),
          '320',
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('P16.00/kg'), findsWidgets);

        await tester.tap(find.text('Save Batch'));
        await tester.pumpAndSettle();

        // Auto-created Restock Purchase of P320.00 appears in Restock Recovery & Ledger
        expect(find.text('P320.00'), findsWidgets);

        // Scroll down and edit the linked batch entry from Parents' Balance Ledger
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -300));
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Edit Entry').first);
        await tester.pumpAndSettle();

        expect(find.text('Edit Cardava Batch'), findsOneWidget);
        await tester.tap(find.text('Total Paid'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('batch_cost_field')),
          '360',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Update Batch'));
        await tester.pumpAndSettle();

        expect(find.text('P360.00'), findsWidgets);

        await cleanUpWidget(tester);
      },
    );

    testWidgets('edits a manual restock purchase entry from ledger', (
      tester,
    ) async {
      await restockRepo.addRestockPurchase(
        date: DateTime.now(),
        amountCentavos: 250000,
        note: 'Initial truck',
      );

      await tester.pumpWidget(buildTestWidget());
      await tester.pumpAndSettle();

      await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Edit Entry'));
      await tester.pumpAndSettle();

      expect(find.text('Edit Restock Purchase'), findsOneWidget);
      await tester.tap(find.text('P5000'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save Changes'));
      await tester.pumpAndSettle();

      expect(find.text('P5,000.00'), findsWidgets);

      await cleanUpWidget(tester);
    });
  });
}
