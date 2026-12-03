import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/database/app_database.dart';
import '../../data/repositories/stock_batch_repository.dart';
import 'database_provider.dart';

/// Provider for StockBatchRepository.
final stockBatchRepositoryProvider = Provider<StockBatchRepository>((ref) {
  final db = ref.watch(databaseProvider);
  return StockBatchRepository(db);
});

/// Stream of stock batches for a specific variety.
final stockBatchesForProductProvider = StreamProvider.autoDispose
    .family<List<StockBatche>, String>((ref, productId) {
      final repo = ref.watch(stockBatchRepositoryProvider);
      return repo.watchBatchesForProduct(productId);
    });

/// Stream of active batch stock summaries keyed by product ID.
final activeStockByProductProvider =
    StreamProvider.autoDispose<Map<String, ProductBatchSummary>>((ref) {
      final repo = ref.watch(stockBatchRepositoryProvider);
      return repo.watchActiveStockByProduct();
    });
