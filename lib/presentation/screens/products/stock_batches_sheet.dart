import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../data/database/app_database.dart';
import '../../../domain/utils/formatters.dart';
import '../../providers/product_providers.dart';
import '../../providers/stock_batch_providers.dart';
import '../../theme/app_theme.dart';
import 'add_stock_batch_dialog.dart';

/// Bottom sheet displaying active/depleted supplier stock batches for a variety
/// and the live weighted-average capital per kg.
class StockBatchesSheet extends ConsumerWidget {
  final Product product;

  const StockBatchesSheet({super.key, required this.product});

  static Future<void> show(BuildContext context, Product product) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => StockBatchesSheet(product: product),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final batchesAsync = ref.watch(stockBatchesForProductProvider(product.id));
    final activeProducts = ref.watch(activeProductsProvider).value ?? [];
    final liveProduct =
        activeProducts.where((p) => p.id == product.id).firstOrNull ?? product;

    return DraggableScrollableSheet(
      initialChildSize: 0.65,
      minChildSize: 0.4,
      maxChildSize: 0.9,
      expand: false,
      builder: (context, scrollController) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      '${liveProduct.name} · Stock Batches',
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                        color: AppTheme.primaryDark,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              batchesAsync.when(
                loading: () => const Expanded(
                  child: Center(child: CircularProgressIndicator()),
                ),
                error: (e, _) =>
                    Expanded(child: Center(child: Text('Error: $e'))),
                data: (batches) {
                  final totalRemaining = batches.fold<int>(
                    0,
                    (sum, b) => sum + b.remainingGrams,
                  );

                  return Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: AppTheme.backgroundLight,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Colors.grey.shade300),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    'ACTIVE STOCK',
                                    style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w700,
                                      color: AppTheme.textSecondary,
                                    ),
                                  ),
                                  Text(
                                    formatWeight(totalRemaining),
                                    style: const TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w900,
                                      color: AppTheme.primaryDark,
                                    ),
                                  ),
                                ],
                              ),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  const Text(
                                    'WEIGHTED-AVG CAPITAL',
                                    style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w700,
                                      color: AppTheme.textSecondary,
                                    ),
                                  ),
                                  Text(
                                    '${formatMoney(liveProduct.capitalCentavos)}/kg',
                                    style: const TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w900,
                                      color: AppTheme.accentGreen,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),
                        Expanded(
                          child: batches.isEmpty
                              ? const Center(
                                  child: Text(
                                    'No supplier batches recorded yet.\nAdd a batch to pool mixed supplier prices automatically.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: AppTheme.textSecondary,
                                    ),
                                  ),
                                )
                              : ListView.builder(
                                  controller: scrollController,
                                  itemCount: batches.length,
                                  itemBuilder: (context, index) {
                                    final b = batches[index];
                                    final isDepleted = b.remainingGrams <= 0;
                                    return Card(
                                      margin: const EdgeInsets.only(bottom: 8),
                                      elevation: 0,
                                      color: isDepleted
                                          ? Colors.grey.shade100
                                          : Colors.white,
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(12),
                                        side: BorderSide(
                                          color: Colors.grey.shade300,
                                        ),
                                      ),
                                      child: ListTile(
                                        title: Text(
                                          '${formatWeight(b.remainingGrams)} left of ${formatWeight(b.initialGrams)} @ ${formatMoney(b.costPerKgCentavos)}/kg',
                                          style: TextStyle(
                                            fontWeight: FontWeight.bold,
                                            fontSize: 14,
                                            color: isDepleted
                                                ? AppTheme.textSecondary
                                                : AppTheme.textPrimary,
                                          ),
                                        ),
                                        subtitle: Text(
                                          '${DateFormat.yMMMd().format(b.date)} · Total: ${formatMoney(b.totalCostCentavos)}'
                                          '${b.supplierNote != null ? ' · ${b.supplierNote}' : ''}',
                                          style: const TextStyle(fontSize: 12),
                                        ),
                                        trailing: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            IconButton(
                                              icon: const Icon(
                                                Icons.edit_outlined,
                                                color: AppTheme.primaryDark,
                                              ),
                                              tooltip: 'Edit Batch',
                                              onPressed: () =>
                                                  AddStockBatchDialog.show(
                                                    context,
                                                    preselectedProduct:
                                                        liveProduct,
                                                    existingBatch: b,
                                                  ),
                                            ),
                                            IconButton(
                                              icon: const Icon(
                                                Icons.delete_outline,
                                                color: AppTheme.dangerColor,
                                              ),
                                              tooltip: 'Delete Batch',
                                              onPressed: () async {
                                                final confirm = await showDialog<bool>(
                                                  context: context,
                                                  builder: (ctx) => AlertDialog(
                                                    title: const Text(
                                                      'Delete Stock Batch?',
                                                    ),
                                                    content: Text(
                                                      'Delete ${formatWeight(b.initialGrams)} batch (${formatMoney(b.totalCostCentavos)}) and its linked restock entry?',
                                                    ),
                                                    actions: [
                                                      TextButton(
                                                        onPressed: () =>
                                                            Navigator.of(ctx)
                                                                .pop(false),
                                                        child: const Text(
                                                          'Cancel',
                                                        ),
                                                      ),
                                                      ElevatedButton(
                                                        style:
                                                            ElevatedButton.styleFrom(
                                                              backgroundColor:
                                                                  AppTheme
                                                                      .accentRed,
                                                              foregroundColor:
                                                                  Colors.white,
                                                            ),
                                                        onPressed: () =>
                                                            Navigator.of(ctx)
                                                                .pop(true),
                                                        child: const Text(
                                                          'Delete',
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                );
                                                if (confirm != true) return;
                                                try {
                                                  await ref
                                                      .read(
                                                        stockBatchRepositoryProvider,
                                                      )
                                                      .deleteBatch(b.id);
                                                } catch (e) {
                                                  if (context.mounted) {
                                                    ScaffoldMessenger.of(
                                                      context,
                                                    ).showSnackBar(
                                                      SnackBar(
                                                        backgroundColor:
                                                            AppTheme
                                                                .dangerColor,
                                                        content: Text('$e'),
                                                      ),
                                                    );
                                                  }
                                                }
                                              },
                                            ),
                                          ],
                                        ),
                                      ),
                                    );
                                  },
                                ),
                        ),
                        const SizedBox(height: 10),
                        ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppTheme.primaryDark,
                            foregroundColor: Colors.white,
                            minimumSize: const Size.fromHeight(48),
                          ),
                          icon: const Icon(Icons.add),
                          label: const Text(
                            'Add Supplier Batch',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                          onPressed: () => AddStockBatchDialog.show(
                            context,
                            preselectedProduct: liveProduct,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ],
          ),
        );
      },
    );
  }
}
