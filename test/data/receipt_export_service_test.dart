import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pos/data/services/receipt_export_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('com.banana.pos/receipt_export');
  final service = ReceiptExportService();
  final samplePng = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A]);
  final sampleDate = DateTime(2026, 11, 29, 17, 5, 9);

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  group('ReceiptExportService', () {
    test('buildReceiptFileName formats deterministic sanitized filename', () {
      final name = ReceiptExportService.buildReceiptFileName(
        saleId: '42',
        createdAt: sampleDate,
      );
      expect(name, equals('banana_pos_receipt_42_20261129_170509.png'));

      final uuidName = ReceiptExportService.buildReceiptFileName(
        saleId: '12345678-9abc-4def-8000-000000000001',
        createdAt: sampleDate,
      );
      expect(
        uuidName,
        equals('banana_pos_receipt_12345678_20261129_170509.png'),
      );
    });

    test('saveReceiptPhoto sends pngBytes and fileName over platform channel', () async {
      MethodCall? capturedCall;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            capturedCall = call;
            return 'Pictures/Banana POS/banana_pos_receipt_42_20261129_170509.png';
          });

      final savedPath = await service.saveReceiptPhoto(
        pngBytes: samplePng,
        saleId: '42',
        createdAt: sampleDate,
      );

      expect(capturedCall?.method, equals('saveReceiptPhoto'));
      final args = Map<String, dynamic>.from(capturedCall!.arguments as Map);
      expect(args['pngBytes'], equals(samplePng));
      expect(
        args['fileName'],
        equals('banana_pos_receipt_42_20261129_170509.png'),
      );
      expect(
        savedPath,
        equals('Pictures/Banana POS/banana_pos_receipt_42_20261129_170509.png'),
      );
    });

    test(
      'printReceipt sends pngBytes and jobName over platform channel',
      () async {
        MethodCall? capturedCall;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              capturedCall = call;
              return true;
            });

        final ok = await service.printReceipt(
          pngBytes: samplePng,
          saleId: '42',
        );

        expect(ok, isTrue);
        expect(capturedCall?.method, equals('printReceipt'));
        final args = Map<String, dynamic>.from(capturedCall!.arguments as Map);
        expect(args['pngBytes'], equals(samplePng));
        expect(args['jobName'], equals('Banana POS Receipt #42'));
      },
    );

    test('rejects empty pngBytes before invoking platform channel', () async {
      await expectLater(
        () => service.saveReceiptPhoto(
          pngBytes: Uint8List(0),
          saleId: '1',
          createdAt: sampleDate,
        ),
        throwsArgumentError,
      );
      await expectLater(
        () => service.printReceipt(pngBytes: Uint8List(0), saleId: '1'),
        throwsArgumentError,
      );
    });

    test('propagates PlatformException as descriptive Exception', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            throw PlatformException(code: 'SAVE_FAILED', message: 'Disk full');
          });

      await expectLater(
        () => service.saveReceiptPhoto(
          pngBytes: samplePng,
          saleId: '7',
          createdAt: sampleDate,
        ),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('Disk full'),
          ),
        ),
      );
    });
  });
}
