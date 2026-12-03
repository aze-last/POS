import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../data/database/app_database.dart';
import '../../../domain/utils/formatters.dart';
import '../../providers/payout_providers.dart';
import '../../providers/restock_providers.dart';
import '../../providers/stock_batch_providers.dart';
import '../../theme/app_theme.dart';
import '../../widgets/capital_vs_gain_cards.dart';
import '../products/add_stock_batch_dialog.dart';
import '../summary/daily_summary_screen.dart';

/// Screen managing produce restock funding and running repayment balance to parents.
class ParentsBalanceScreen extends ConsumerWidget {
  const ParentsBalanceScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ledgerAsync = ref.watch(parentsBalanceLedgerProvider);
    final purchasesAsync = ref.watch(restockPurchasesProvider);
    final recoveryAsync = ref.watch(allTimeRestockRecoveryProvider);

    return Scaffold(
      appBar: AppBar(title: const Text("Parents' Balance Ledger")),
      body: CustomScrollView(
        slivers: [
          // Top Restock Capital vs Sales / Gain Recovery Card
          SliverToBoxAdapter(
            child: recoveryAsync.when(
              loading: () => const SizedBox.shrink(),
              error: (_, _) => const SizedBox.shrink(),
              data: (recovery) => Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                child: RestockRecoveryCard(
                  recovery: recovery,
                  periodSubtitle: 'All-time restock vs cash in',
                ),
              ),
            ),
          ),

          // Running Balance Summary Card
          SliverToBoxAdapter(
            child: ledgerAsync.when(
              loading: () => const LinearProgressIndicator(),
              error: (e, _) => Text('Error: $e'),
              data: (ledger) {
                final isOwed = ledger.outstandingBalanceCentavos > 0;
                final isOverpaid = ledger.outstandingBalanceCentavos < 0;

                return Container(
                  margin: const EdgeInsets.all(16),
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: AppTheme.primaryDark,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'OUTSTANDING BALANCE OWED',
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.5,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        formatMoney(ledger.outstandingBalanceCentavos.abs()),
                        style: TextStyle(
                          color: isOverpaid
                              ? AppTheme.accentGreen
                              : Colors.white,
                          fontSize: 32,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        isOwed
                            ? 'Owed to parents for restock capital'
                            : isOverpaid
                            ? 'Overpaid / Credit with parents'
                            : 'All restock capital fully repaid',
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 16),
                      const Divider(color: Colors.white24),
                      const SizedBox(height: 8),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'TOTAL RESTOCK SPEND',
                                style: TextStyle(
                                  color: Colors.white60,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                formatMoney(ledger.totalRestockSpendCentavos),
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              const Text(
                                'RETURNED VIA PAYOUTS',
                                style: TextStyle(
                                  color: Colors.white60,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                formatMoney(
                                  ledger.totalReturnedToParentsCentavos,
                                ),
                                style: const TextStyle(
                                  color: AppTheme.accentGreen,
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ],
                  ),
                );
              },
            ),
          ),

          // This Week's Overview Card (To Parents & Salary)
          const SliverToBoxAdapter(child: _WeeklyOverviewCard()),

          // Section Header + Add Variety Batch shortcut
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'RESTOCK PURCHASE ENTRIES',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: AppTheme.textSecondary,
                      letterSpacing: 0.5,
                    ),
                  ),
                  TextButton.icon(
                    icon: const Icon(Icons.layers_outlined, size: 16),
                    label: const Text('Add Variety Batch'),
                    onPressed: () => AddStockBatchDialog.show(context),
                  ),
                ],
              ),
            ),
          ),

          // Purchases list
          purchasesAsync.when(
            loading: () => const SliverToBoxAdapter(
              child: Center(child: CircularProgressIndicator()),
            ),
            error: (e, _) => SliverToBoxAdapter(child: Text('Error: $e')),
            data: (purchases) {
              if (purchases.isEmpty) {
                return const SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: Padding(
                      padding: EdgeInsets.all(24.0),
                      child: Text(
                        'No restock purchases recorded yet.\nTap "+ Add Restock Purchase" to log capital funding.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: AppTheme.textSecondary),
                      ),
                    ),
                  ),
                );
              }

              return SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                sliver: SliverList(
                  delegate: SliverChildBuilderDelegate((context, index) {
                    final item = purchases[index];
                    return Card(
                      margin: const EdgeInsets.only(bottom: 10),
                      elevation: 0,
                      color: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: BorderSide(color: Colors.grey.shade300),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: AppTheme.primaryDark.withValues(
                                  alpha: 0.1,
                                ),
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(
                                Icons.local_shipping_outlined,
                                color: AppTheme.primaryDark,
                                size: 24,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      Text(
                                        DateFormat.yMMMd().format(item.date),
                                        style: const TextStyle(
                                          fontWeight: FontWeight.bold,
                                          fontSize: 14,
                                        ),
                                      ),
                                      Text(
                                        formatMoney(item.amountCentavos),
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w900,
                                          fontSize: 16,
                                          color: AppTheme.primaryDark,
                                        ),
                                      ),
                                    ],
                                  ),
                                  if (item.note != null &&
                                      item.note!.isNotEmpty) ...[
                                    const SizedBox(height: 2),
                                    Text(
                                      item.note!,
                                      style: const TextStyle(
                                        color: AppTheme.textSecondary,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            IconButton(
                              icon: const Icon(
                                Icons.edit_outlined,
                                color: AppTheme.primaryDark,
                              ),
                              tooltip: 'Edit Entry',
                              onPressed: () async {
                                final linkedBatch = await ref
                                    .read(stockBatchRepositoryProvider)
                                    .getBatchByRestockPurchaseId(item.id);
                                if (!context.mounted) return;
                                if (linkedBatch != null) {
                                  await AddStockBatchDialog.show(
                                    context,
                                    existingBatch: linkedBatch,
                                  );
                                } else {
                                  await _showRestockDialog(
                                    context,
                                    ref,
                                    existing: item,
                                  );
                                }
                              },
                            ),
                            IconButton(
                              icon: const Icon(
                                Icons.delete_outline,
                                color: Colors.grey,
                              ),
                              tooltip: 'Delete Entry',
                              onPressed: () async {
                                final confirm = await showDialog<bool>(
                                  context: context,
                                  builder: (ctx) => AlertDialog(
                                    title: const Text(
                                      'Delete Restock Purchase?',
                                    ),
                                    content: Text(
                                      'Delete restock purchase of ${formatMoney(item.amountCentavos)}?',
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () =>
                                            Navigator.of(ctx).pop(false),
                                        child: const Text('Cancel'),
                                      ),
                                      ElevatedButton(
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor: AppTheme.accentRed,
                                          foregroundColor: Colors.white,
                                        ),
                                        onPressed: () =>
                                            Navigator.of(ctx).pop(true),
                                        child: const Text('Delete'),
                                      ),
                                    ],
                                  ),
                                );

                                if (confirm == true) {
                                  await ref
                                      .read(restockRepositoryProvider)
                                      .deleteRestockPurchase(item.id);
                                }
                              },
                            ),
                          ],
                        ),
                      ),
                    );
                  }, childCount: purchases.length),
                ),
              );
            },
          ),
          const SliverToBoxAdapter(child: SizedBox(height: 80)),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppTheme.primaryDark,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add),
        label: const Text('Add Restock Purchase'),
        onPressed: () => _showRestockDialog(context, ref),
      ),
    );
  }

  static Future<void> _showRestockDialog(
    BuildContext context,
    WidgetRef ref, {
    RestockPurchase? existing,
  }) async {
    final isEditing = existing != null;
    final amountController = TextEditingController(
      text: isEditing ? formatCentavosToDecimal(existing.amountCentavos) : '',
    );
    final noteController = TextEditingController(
      text: isEditing ? (existing.note ?? '') : '',
    );
    DateTime pickedDate = existing?.date ?? DateTime.now();

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: Text(
            isEditing ? 'Edit Restock Purchase' : 'Add Restock Purchase',
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Date: ${DateFormat.yMMMd().format(pickedDate)}',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: amountController,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(
                  labelText: 'Amount (Pesos)',
                  prefixText: 'P ',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                children: [500, 1000, 2000, 5000].map((pesos) {
                  return ActionChip(
                    label: Text('P$pesos'),
                    onPressed: () {
                      setState(() {
                        amountController.text = pesos.toString();
                      });
                    },
                  );
                }).toList(),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: noteController,
                decoration: const InputDecoration(
                  labelText: 'Supplier / Note (optional)',
                  hintText: 'e.g. 5 crates Cardava from Davao',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () async {
                final centavos = parsePesoStringToCentavos(
                  amountController.text,
                );
                if (centavos == null || centavos <= 0) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Please enter a valid amount'),
                    ),
                  );
                  return;
                }

                try {
                  final repo = ref.read(restockRepositoryProvider);
                  final note = noteController.text.trim().isNotEmpty
                      ? noteController.text.trim()
                      : null;
                  if (isEditing) {
                    await repo.updateRestockPurchase(
                      id: existing.id,
                      amountCentavos: centavos,
                      note: note,
                    );
                  } else {
                    await repo.addRestockPurchase(
                      date: pickedDate,
                      amountCentavos: centavos,
                      note: note,
                    );
                  }

                  if (ctx.mounted) {
                    Navigator.of(ctx).pop();
                  }
                } catch (e) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        backgroundColor: AppTheme.accentRed,
                        content: Text('$e'),
                      ),
                    );
                  }
                }
              },
              child: Text(isEditing ? 'Save Changes' : 'Save Purchase'),
            ),
          ],
        ),
      ),
    );
  }
}

class _WeeklyOverviewCard extends ConsumerWidget {
  const _WeeklyOverviewCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final weeklyAsync = ref.watch(weeklySummaryStateProvider(today));

    return weeklyAsync.when(
      loading: () => const SizedBox.shrink(),
      error: (e, _) => const SizedBox.shrink(),
      data: (weekly) {
        final calc = weekly.calculation;
        final gains = weekly.gainsSummary;
        final startFmt = DateFormat.MMMd().format(weekly.startOfWeek);
        final endFmt = DateFormat.MMMd().format(weekly.endOfWeek);
        final gainColor = gains.isNetLoss
            ? AppTheme.accentRed
            : AppTheme.accentGreen;

        return Container(
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.grey.shade300),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.calendar_view_week,
                        size: 18,
                        color: AppTheme.primaryDark,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'THIS WEEK ($startFmt – $endFmt)',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: AppTheme.textSecondary,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ],
                  ),
                  Text(
                    formatBasisPointsPercent(
                      gains.netGainBasisPoints,
                      includePlus: true,
                    ),
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: gainColor,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'CAPITAL SOLD THIS WEEK',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          formatMoney(calc.totalCapitalSoldCentavos),
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w900,
                            color: AppTheme.primaryDark,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'NET GAIN THIS WEEK',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          formatMoney(calc.totalNetProfitCentavos),
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w900,
                            color: gainColor,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                'To Parents: ${formatMoney(calc.totalToParentsCentavos)} · Salary: ${formatMoney(calc.totalSalaryCentavos)} (${calc.lockedDaysCount}/7 locked)',
                style: const TextStyle(
                  fontSize: 11,
                  color: AppTheme.textSecondary,
                ),
              ),
              const SizedBox(height: 12),
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () {
                  ref
                      .read(summaryViewModeProvider.notifier)
                      .setMode(SummaryViewMode.weekly);
                  ref.read(selectedWeeklyDateProvider.notifier).setThisWeek();
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const DailySummaryScreen(),
                    ),
                  );
                },
                child: const Padding(
                  padding: EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Text(
                        'View Full Weekly Breakdown',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: AppTheme.primaryDark,
                        ),
                      ),
                      SizedBox(width: 4),
                      Icon(
                        Icons.arrow_forward,
                        size: 14,
                        color: AppTheme.primaryDark,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
