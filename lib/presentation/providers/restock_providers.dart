import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/database/app_database.dart';
import '../../data/repositories/restock_repository.dart';
import '../../domain/services/gains_calculator.dart';
import '../../domain/services/payout_calculator.dart';
import 'database_provider.dart';

/// Provider for RestockRepository.
final restockRepositoryProvider = Provider<RestockRepository>((ref) {
  final db = ref.watch(databaseProvider);
  return RestockRepository(db);
});

/// Stream of all restock purchases.
final restockPurchasesProvider =
    StreamProvider.autoDispose<List<RestockPurchase>>((ref) {
      final repo = ref.watch(restockRepositoryProvider);
      return repo.watchAllRestockPurchases();
    });

/// Stream of running parents balance ledger.
final parentsBalanceLedgerProvider =
    StreamProvider.autoDispose<ParentsBalanceLedger>((ref) {
      final repo = ref.watch(restockRepositoryProvider);
      return repo.watchParentsBalanceLedger();
    });

/// Stream of all-time Restock Capital Recovery vs Sales & Net Gain.
final allTimeRestockRecoveryProvider =
    StreamProvider.autoDispose<RestockRecoverySummary>((ref) {
      final repo = ref.watch(restockRepositoryProvider);
      return repo.watchRestockRecoverySummary();
    });

/// Stream of weekly Restock Capital Recovery for the Monday–Sunday week containing [referenceDate].
final weeklyRestockRecoveryProvider = StreamProvider.autoDispose
    .family<RestockRecoverySummary, DateTime>((ref, referenceDate) {
      final repo = ref.watch(restockRepositoryProvider);
      final monday = PayoutCalculator.getMondayOfWeek(referenceDate);
      final sunday = PayoutCalculator.getSundayOfWeek(referenceDate);
      return repo.watchRestockRecoverySummary(
        startDate: monday,
        endDate: sunday,
      );
    });
