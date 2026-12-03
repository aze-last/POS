import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/database/app_database.dart';
import '../../../domain/services/batch_cost_calculator.dart';
import '../../../domain/services/pricing_calculator.dart';
import '../../../domain/utils/formatters.dart';
import '../../providers/product_providers.dart';
import '../../providers/stock_batch_providers.dart';
import '../../theme/app_theme.dart';

/// Modal dialog for adding or editing a supplier stock batch per banana variety.
///
/// Supports either Cost/kg or Total Paid input (computing the counterpart
/// with integer round-half-up arithmetic) and previews the updated
/// weighted-average capital/kg before saving.
class AddStockBatchDialog extends ConsumerStatefulWidget {
  final Product? preselectedProduct;
  final StockBatche? existingBatch;

  const AddStockBatchDialog({
    super.key,
    this.preselectedProduct,
    this.existingBatch,
  });

  static Future<bool?> show(
    BuildContext context, {
    Product? preselectedProduct,
    StockBatche? existingBatch,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (_) => AddStockBatchDialog(
        preselectedProduct: preselectedProduct,
        existingBatch: existingBatch,
      ),
    );
  }

  @override
  ConsumerState<AddStockBatchDialog> createState() =>
      _AddStockBatchDialogState();
}

class _AddStockBatchDialogState extends ConsumerState<AddStockBatchDialog> {
  String? _selectedProductId;
  bool _inputTotalPaid = false;
  bool _isSaving = false;

  final _kgController = TextEditingController();
  final _gController = TextEditingController();
  final _costController = TextEditingController();
  final _noteController = TextEditingController();

  @override
  void initState() {
    super.initState();
    final existing = widget.existingBatch;
    if (existing != null) {
      _selectedProductId = existing.productId;
      _kgController.text = (existing.initialGrams ~/ 1000).toString();
      final remG = existing.initialGrams % 1000;
      if (remG > 0) _gController.text = remG.toString();
      _costController.text = formatCentavosToDecimal(
        existing.costPerKgCentavos,
      );
      _noteController.text = existing.supplierNote ?? '';
    } else {
      _selectedProductId = widget.preselectedProduct?.id;
    }
  }

  @override
  void dispose() {
    _kgController.dispose();
    _gController.dispose();
    _costController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  int get _computedGrams {
    final kg = int.tryParse(_kgController.text.trim()) ?? 0;
    final g = int.tryParse(_gController.text.trim()) ?? 0;
    if (kg < 0 || g < 0 || g > 999) return 0;
    return kg * 1000 + g;
  }

  bool get _hasValidGramsField {
    final gText = _gController.text.trim();
    if (gText.isEmpty) return true;
    final g = int.tryParse(gText);
    return g != null && g >= 0 && g <= 999;
  }

  void _addQuickKg(int addKg) {
    final current = _computedGrams;
    final next = current + addKg * 1000;
    setState(() {
      _kgController.text = (next ~/ 1000).toString();
      final remG = next % 1000;
      _gController.text = remG == 0 ? '' : remG.toString();
    });
  }

  @override
  Widget build(BuildContext context) {
    final existing = widget.existingBatch;
    final isEditing = existing != null;

    final activeProductsAsync = ref.watch(activeProductsProvider);
    final products = activeProductsAsync.value ?? [];

    if (_selectedProductId == null && products.isNotEmpty) {
      _selectedProductId = products.first.id;
    }

    final productId = _selectedProductId;
    final selectedProduct =
        widget.preselectedProduct ??
        products.where((p) => p.id == productId).firstOrNull;
    final existingBatches = productId != null
        ? (ref.watch(stockBatchesForProductProvider(productId)).value ?? [])
        : <StockBatche>[];

    final grams = _computedGrams;
    final parsedCost = parsePesoStringToCentavos(_costController.text);

    int? previewCostPerKg;
    int? previewTotalCost;
    int? previewWeightedAvg;

    if (grams > 0 && parsedCost != null && parsedCost > 0) {
      if (_inputTotalPaid) {
        previewTotalCost = parsedCost;
        previewCostPerKg = BatchCostCalculator.computeCostPerKgFromTotal(
          totalCostCentavos: parsedCost,
          grams: grams,
        );
      } else {
        previewCostPerKg = parsedCost;
        previewTotalCost = PricingCalculator.computeLineCapital(
          grams: grams,
          capitalPerKgCentavos: parsedCost,
        );
      }

      final int previewRemainingGrams;
      if (isEditing) {
        final consumed = existing.initialGrams > existing.remainingGrams
            ? existing.initialGrams - existing.remainingGrams
            : 0;
        previewRemainingGrams = grams > consumed ? grams - consumed : 0;
      } else {
        previewRemainingGrams = grams;
      }

      final snapshots = [
        for (final b in existingBatches)
          if (!isEditing || b.id != existing.id)
            BatchStockSnapshot(
              id: b.id,
              initialGrams: b.initialGrams,
              remainingGrams: b.remainingGrams,
              costPerKgCentavos: b.costPerKgCentavos,
            ),
        BatchStockSnapshot(
          id: isEditing ? existing.id : 'preview-batch',
          initialGrams: grams,
          remainingGrams: previewRemainingGrams,
          costPerKgCentavos: previewCostPerKg,
        ),
      ];
      previewWeightedAvg = BatchCostCalculator.computeWeightedAverageCostPerKg(
        snapshots,
      );
    }

    return AlertDialog(
      title: Text(
        isEditing
            ? 'Edit ${selectedProduct?.name ?? 'Variety'} Batch'
            : widget.preselectedProduct != null
            ? 'Add ${widget.preselectedProduct!.name} Batch'
            : 'Add Variety Stock Batch',
      ),
      content: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!isEditing && widget.preselectedProduct == null) ...[
                if (products.isEmpty)
                  const Text('No active banana varieties.')
                else
                  DropdownButtonFormField<String>(
                    initialValue: _selectedProductId,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Banana Variety',
                      border: OutlineInputBorder(),
                    ),
                    items: products.map((p) {
                      return DropdownMenuItem(
                        value: p.id,
                        child: Text(
                          '${p.name} (Current: ${formatMoney(p.capitalCentavos)}/kg)',
                        ),
                      );
                    }).toList(),
                    onChanged: (id) => setState(() => _selectedProductId = id),
                  ),
                const SizedBox(height: 12),
              ],
              const Text(
                'Batch Weight:',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('batch_kg_field'),
                      controller: _kgController,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      decoration: const InputDecoration(
                        labelText: 'Kilograms',
                        suffixText: 'kg',
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      key: const Key('batch_g_field'),
                      controller: _gController,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      decoration: const InputDecoration(
                        labelText: 'Grams (0-999)',
                        suffixText: 'g',
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                children: [5, 10, 20, 50].map((kg) {
                  return ActionChip(
                    label: Text('+$kg kg'),
                    onPressed: () => _addQuickKg(kg),
                  );
                }).toList(),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: ChoiceChip(
                      label: const Center(child: Text('Cost/kg')),
                      selected: !_inputTotalPaid,
                      onSelected: (_) =>
                          setState(() => _inputTotalPaid = false),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ChoiceChip(
                      label: const Center(child: Text('Total Paid')),
                      selected: _inputTotalPaid,
                      onSelected: (_) => setState(() => _inputTotalPaid = true),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('batch_cost_field'),
                controller: _costController,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: _inputTotalPaid
                      ? 'Total Paid (Pesos)'
                      : 'Supplier Price per kg (Pesos)',
                  prefixText: 'P ',
                  border: const OutlineInputBorder(),
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('batch_note_field'),
                controller: _noteController,
                decoration: const InputDecoration(
                  labelText: 'Supplier / Note (optional)',
                  hintText: 'e.g. Supplier 1 Davao',
                  border: OutlineInputBorder(),
                ),
              ),
              if (previewCostPerKg != null && previewTotalCost != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.backgroundLight,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.grey.shade300),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Total Cost: ${formatMoney(previewTotalCost)} · Effective: ${formatMoney(previewCostPerKg)}/kg',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: AppTheme.textPrimary,
                        ),
                      ),
                      if (previewWeightedAvg != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          'New Weighted-Avg Capital: ${formatMoney(previewWeightedAvg)}/kg',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w900,
                            color: AppTheme.accentGreen,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isSaving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _isSaving
              ? null
              : () async {
                  if (productId == null) return;
                  if (!_hasValidGramsField || grams <= 0) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Enter a valid batch weight (> 0 g)'),
                      ),
                    );
                    return;
                  }
                  if (parsedCost == null || parsedCost <= 0) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Enter a valid cost amount (> P0.00)'),
                      ),
                    );
                    return;
                  }

                  setState(() => _isSaving = true);
                  try {
                    final repo = ref.read(stockBatchRepositoryProvider);
                    if (isEditing) {
                      await repo.updateBatch(
                        id: existing.id,
                        initialGrams: grams,
                        costPerKgCentavos: _inputTotalPaid ? null : parsedCost,
                        totalCostCentavos: _inputTotalPaid ? parsedCost : null,
                        supplierNote: _noteController.text,
                      );
                    } else {
                      await repo.addBatch(
                        productId: productId,
                        date: DateTime.now(),
                        initialGrams: grams,
                        costPerKgCentavos: _inputTotalPaid ? null : parsedCost,
                        totalCostCentavos: _inputTotalPaid ? parsedCost : null,
                        supplierNote: _noteController.text,
                      );
                    }
                    if (context.mounted) {
                      Navigator.of(context).pop(true);
                    }
                  } catch (e) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          backgroundColor: AppTheme.dangerColor,
                          content: Text('$e'),
                        ),
                      );
                    }
                  } finally {
                    if (mounted) {
                      setState(() => _isSaving = false);
                    }
                  }
                },
          child: Text(isEditing ? 'Update Batch' : 'Save Batch'),
        ),
      ],
    );
  }
}
