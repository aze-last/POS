import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../data/repositories/sale_repository.dart';
import '../../../data/services/receipt_export_service.dart';
import '../../../domain/services/pricing_calculator.dart';
import '../../../domain/utils/formatters.dart';
import '../../theme/app_theme.dart';

/// Clean receipt modal dialog shown after completing a sale (or from history).
class ReceiptDialog extends ConsumerStatefulWidget {
  final CompletedSaleResult result;
  final String primaryButtonLabel;

  const ReceiptDialog({
    super.key,
    required this.result,
    this.primaryButtonLabel = 'Done · New Sale',
  });

  static Future<void> show(
    BuildContext context,
    CompletedSaleResult result, {
    String primaryButtonLabel = 'Done · New Sale',
  }) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) =>
          ReceiptDialog(result: result, primaryButtonLabel: primaryButtonLabel),
    );
  }

  @override
  ConsumerState<ReceiptDialog> createState() => _ReceiptDialogState();
}

class _ReceiptDialogState extends ConsumerState<ReceiptDialog> {
  final GlobalKey _receiptBoundaryKey = GlobalKey();
  bool _isPrinting = false;
  bool _isSaving = false;
  String? _statusMessage;
  bool _isStatusError = false;

  bool get _isBusy => _isPrinting || _isSaving;

  Future<Uint8List> _captureReceiptPng() async {
    final renderObject = _receiptBoundaryKey.currentContext?.findRenderObject();
    if (renderObject is! RenderRepaintBoundary) {
      throw StateError('Receipt preview is not ready yet.');
    }
    final ui.Image image = await renderObject.toImage(pixelRatio: 3.0);
    try {
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) {
        throw StateError('Could not encode receipt image.');
      }
      return byteData.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  }

  Future<void> _handleSavePhoto() async {
    if (_isBusy) return;
    setState(() {
      _isSaving = true;
      _statusMessage = null;
      _isStatusError = false;
    });
    try {
      final pngBytes = await _captureReceiptPng();
      final sale = widget.result.sale;
      final savedLocation = await ref
          .read(receiptExportServiceProvider)
          .saveReceiptPhoto(
            pngBytes: pngBytes,
            saleId: sale.id,
            createdAt: sale.createdAt,
          );
      if (!mounted) return;
      setState(() {
        _statusMessage = 'Saved photo to $savedLocation';
        _isStatusError = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _statusMessage = 'Save failed: $e';
        _isStatusError = true;
      });
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  Future<void> _handlePrint() async {
    if (_isBusy) return;
    setState(() {
      _isPrinting = true;
      _statusMessage = null;
      _isStatusError = false;
    });
    try {
      final pngBytes = await _captureReceiptPng();
      final sale = widget.result.sale;
      final started = await ref
          .read(receiptExportServiceProvider)
          .printReceipt(pngBytes: pngBytes, saleId: sale.id);
      if (!mounted) return;
      setState(() {
        _statusMessage = started
            ? 'Print preview opened for Receipt #${sale.id}'
            : 'Print cancelled.';
        _isStatusError = !started;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _statusMessage = 'Print failed: $e';
        _isStatusError = true;
      });
    } finally {
      if (mounted) {
        setState(() => _isPrinting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final sale = widget.result.sale;
    final items = widget.result.items;
    final dateFormat = DateFormat('MMM d, yyyy · h:mm a');

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      titlePadding: const EdgeInsets.fromLTRB(24, 20, 24, 8),
      contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: Colors.green.shade100,
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.check, color: Colors.green, size: 28),
          ),
          const SizedBox(width: 12),
          const Expanded(
            child: Text(
              'Sale Complete',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 22),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: double.maxFinite,
        child: SingleChildScrollView(
          child: RepaintBoundary(
            key: _receiptBoundaryKey,
            child: Container(
              color: Colors.white,
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'BANANA POS',
                        style: TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 14,
                          letterSpacing: 0.8,
                          color: AppTheme.textPrimary,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          'Receipt #${formatShortId(sale.id)}',
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.end,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 13,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    dateFormat.format(sale.createdAt),
                    style: const TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: 13,
                    ),
                  ),
                  const Divider(height: 20),
                  // Itemized list with largest-remainder discount allocation
                  Builder(
                    builder: (context) {
                      final itemValues = items
                          .map(
                            (i) => PricingCalculator.computeLineValue(
                              grams: i.grams,
                              pricePerKgCentavos: i.pricePerKgCentavos,
                            ),
                          )
                          .toList();
                      final allocatedDiscounts =
                          widget.result.discountCentavos > 0
                          ? PricingCalculator.allocateDiscount(
                              lineValuesCentavos: itemValues,
                              totalDiscountCentavos:
                                  widget.result.discountCentavos,
                            )
                          : List<int>.filled(items.length, 0);

                      return Column(
                        children: List.generate(items.length, (idx) {
                          final item = items[idx];
                          final lineVal = itemValues[idx];
                          final weightStr = formatWeight(item.grams);
                          final disc = allocatedDiscounts[idx];

                          return Padding(
                            padding: const EdgeInsets.only(bottom: 8.0),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '${item.productNameSnapshot} ($weightStr @ ${formatMoney(item.pricePerKgCentavos)}/kg)',
                                        style: const TextStyle(fontSize: 15),
                                      ),
                                      if (disc > 0)
                                        Text(
                                          'Line Discount: -${formatMoney(disc)}',
                                          style: const TextStyle(
                                            color: Colors.green,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                Text(
                                  formatMoney(lineVal),
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 15,
                                  ),
                                ),
                              ],
                            ),
                          );
                        }),
                      );
                    },
                  ),
                  const Divider(height: 20),
                  // Exact Total
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Exact Total:',
                        style: TextStyle(fontSize: 15),
                      ),
                      Text(
                        formatMoney(sale.exactTotalCentavos),
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 15,
                        ),
                      ),
                    ],
                  ),
                  if (widget.result.discountCentavos > 0) ...[
                    const SizedBox(height: 6),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'Discount:',
                          style: TextStyle(color: Colors.green, fontSize: 15),
                        ),
                        Text(
                          '-${formatMoney(widget.result.discountCentavos)}',
                          style: const TextStyle(
                            color: Colors.green,
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 6),
                  // Charged
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Flexible(
                        child: Text(
                          'Amount Charged:',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      Flexible(
                        child: Text(
                          formatMoney(sale.chargedCentavos),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.end,
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  // Paid
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Flexible(
                        child: Text(
                          'Amount Paid:',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 15),
                        ),
                      ),
                      Flexible(
                        child: Text(
                          formatMoney(sale.paidCentavos),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.end,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const Divider(height: 20),
                  // Big Change Display
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.green.shade50,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.green.shade300),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Flexible(
                          child: Text(
                            'CHANGE DUE',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                              color: Colors.green,
                            ),
                          ),
                        ),
                        Flexible(
                          child: Text(
                            formatMoney(sale.changeCentavos),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.end,
                            style: TextStyle(
                              fontSize: 24,
                              fontWeight: FontWeight.bold,
                              color: Colors.green.shade800,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      actionsPadding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
      actions: [
        SizedBox(
          width: double.maxFinite,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_statusMessage != null) ...[
                Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: _isStatusError
                        ? Colors.red.shade50
                        : Colors.green.shade50,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: _isStatusError
                          ? Colors.red.shade300
                          : Colors.green.shade300,
                    ),
                  ),
                  child: Text(
                    _statusMessage!,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: _isStatusError
                          ? AppTheme.dangerColor
                          : Colors.green.shade800,
                    ),
                  ),
                ),
              ],
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      icon: _isPrinting
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.print_outlined, size: 18),
                      label: const Text(
                        'Print',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onPressed: _isBusy ? null : _handlePrint,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      icon: _isSaving
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.save_alt_rounded, size: 18),
                      label: const Text(
                        'Save Photo',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onPressed: _isBusy ? null : _handleSavePhoto,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size.fromHeight(50),
                  backgroundColor: AppTheme.primaryDark,
                ),
                onPressed: _isBusy ? null : () => Navigator.of(context).pop(),
                child: Text(
                  widget.primaryButtonLabel,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
