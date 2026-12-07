import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pos/domain/models/weight.dart';
import 'package:pos/presentation/providers/cart_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ProviderContainer container;

  setUp(() {
    container = ProviderContainer();
  });

  tearDown(() {
    container.dispose();
  });

  CartLine line({
    required String id,
    String productId = 'p-cardava',
    String productName = 'Cardava',
    required int grams,
    int pricePerKgCentavos = 9000,
    int capitalPerKgCentavos = 6000,
  }) {
    return CartLine(
      id: id,
      productId: productId,
      productName: productName,
      weight: Weight.fromGrams(grams),
      pricePerKgCentavos: pricePerKgCentavos,
      capitalPerKgCentavos: capitalPerKgCentavos,
    );
  }

  group('CartNotifier addLine merging', () {
    test('merges repeated adds of the same product into one combined line', () {
      final notifier = container.read(cartProvider.notifier);

      notifier.addLine(line(id: 'a', grams: 33000));
      notifier.addLine(line(id: 'b', grams: 33000));

      final lines = container.read(cartProvider).lines;
      expect(lines, hasLength(1), reason: 'same product+price must merge');
      expect(lines.single.id, 'a', reason: 'first line id is kept');
      expect(lines.single.weight.grams, 66000);
      // 66 kg @ P90.00/kg = P5,940.00
      expect(lines.single.lineValueCentavos, 594000);
    });

    test('merges three adds of the same product (33 + 20 + 13 = 66kg)', () {
      final notifier = container.read(cartProvider.notifier);

      notifier.addLine(line(id: 'a', grams: 33000));
      notifier.addLine(line(id: 'b', grams: 20000));
      notifier.addLine(line(id: 'c', grams: 13000));

      final lines = container.read(cartProvider).lines;
      expect(lines, hasLength(1));
      expect(lines.single.weight.grams, 66000);
    });

    test('keeps separate lines when prices differ (different deal)', () {
      final notifier = container.read(cartProvider.notifier);

      notifier.addLine(line(id: 'a', grams: 33000, pricePerKgCentavos: 9000));
      notifier.addLine(line(id: 'b', grams: 33000, pricePerKgCentavos: 8500));

      final lines = container.read(cartProvider).lines;
      expect(lines, hasLength(2));
      expect(lines[0].pricePerKgCentavos, 9000);
      expect(lines[1].pricePerKgCentavos, 8500);
    });

    test('keeps separate lines when capital snapshots differ', () {
      final notifier = container.read(cartProvider.notifier);

      notifier.addLine(line(id: 'a', grams: 33000, capitalPerKgCentavos: 6000));
      notifier.addLine(line(id: 'b', grams: 33000, capitalPerKgCentavos: 6500));

      final lines = container.read(cartProvider).lines;
      expect(lines, hasLength(2));
    });

    test('does not merge different products', () {
      final notifier = container.read(cartProvider.notifier);

      notifier.addLine(line(id: 'a', grams: 33000));
      notifier.addLine(
        line(id: 'b', grams: 33000, productId: 'p-lakatan', productName: 'Lakatan'),
      );

      final lines = container.read(cartProvider).lines;
      expect(lines, hasLength(2));
    });

    test('removeLine still removes a merged line by its kept id', () {
      final notifier = container.read(cartProvider.notifier);

      notifier.addLine(line(id: 'a', grams: 33000));
      notifier.addLine(line(id: 'b', grams: 33000));
      notifier.removeLine('a');

      expect(container.read(cartProvider).lines, isEmpty);
    });

    test('updateLine can still edit the merged line in place', () {
      final notifier = container.read(cartProvider.notifier);

      notifier.addLine(line(id: 'a', grams: 33000));
      notifier.addLine(line(id: 'b', grams: 33000));
      notifier.updateLine('a', Weight.fromGrams(50000), 9500);

      final lines = container.read(cartProvider).lines;
      expect(lines, hasLength(1));
      expect(lines.single.weight.grams, 50000);
      expect(lines.single.pricePerKgCentavos, 9500);
      // 50 kg @ P95.00/kg = P4,750.00
      expect(lines.single.lineValueCentavos, 475000);
    });

    test('checkout math stays consistent for a merged line', () {
      final notifier = container.read(cartProvider.notifier);

      notifier.addLine(line(id: 'a', grams: 33000));
      notifier.addLine(line(id: 'b', grams: 33000));

      final cart = container.read(cartProvider);
      expect(cart.exactTotalCentavos, 594000);
      expect(cart.totalItemCount, 1);
      expect(cart.canComplete, isFalse, reason: 'nothing paid yet');
    });
  });
}
