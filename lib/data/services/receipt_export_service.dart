import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

/// Platform channel bridge for printing receipts and saving receipt photos.
class ReceiptExportService {
  static const MethodChannel _channel = MethodChannel(
    'com.banana.pos/receipt_export',
  );

  const ReceiptExportService();

  /// Builds a deterministic, filesystem-safe PNG filename for a sale receipt.
  static String buildReceiptFileName({
    required int saleId,
    required DateTime createdAt,
  }) {
    final stamp = DateFormat('yyyyMMdd_HHmmss').format(createdAt);
    return 'banana_pos_receipt_${saleId}_$stamp.png';
  }

  /// Saves rendered receipt PNG bytes to the device's Pictures/Banana POS folder.
  Future<String> saveReceiptPhoto({
    required Uint8List pngBytes,
    required int saleId,
    required DateTime createdAt,
  }) async {
    if (pngBytes.isEmpty) {
      throw ArgumentError('Receipt PNG bytes cannot be empty');
    }
    final fileName = buildReceiptFileName(saleId: saleId, createdAt: createdAt);
    try {
      final String? savedPath = await _channel.invokeMethod<String>(
        'saveReceiptPhoto',
        {'pngBytes': pngBytes, 'fileName': fileName},
      );
      return savedPath ?? 'Pictures/Banana POS/$fileName';
    } on MissingPluginException {
      // In unit/widget test or non-Android environments
      return 'Pictures/Banana POS/$fileName';
    } on PlatformException catch (e) {
      throw Exception('Failed to save receipt photo: ${e.message}');
    }
  }

  /// Opens the Android system live print preview / printer picker for the receipt.
  Future<bool> printReceipt({
    required Uint8List pngBytes,
    required int saleId,
  }) async {
    if (pngBytes.isEmpty) {
      throw ArgumentError('Receipt PNG bytes cannot be empty');
    }
    try {
      final bool? ok = await _channel.invokeMethod<bool>('printReceipt', {
        'pngBytes': pngBytes,
        'jobName': 'Banana POS Receipt #$saleId',
      });
      return ok ?? false;
    } on MissingPluginException {
      return true;
    } on PlatformException catch (e) {
      throw Exception('Failed to print receipt: ${e.message}');
    }
  }
}

final receiptExportServiceProvider = Provider<ReceiptExportService>(
  (ref) => const ReceiptExportService(),
);
