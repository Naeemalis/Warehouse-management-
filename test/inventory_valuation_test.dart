import 'package:flutter_test/flutter_test.dart';
import 'package:naeemsoft_wms/domain/inventory_valuation.dart';

void main() {
  group('inventory write-off valuation', () {
    test('values base quantity using original receipt unit cost and factor', () {
      expect(calculateInventoryWriteOffCostMinor(
        quantityBase: 24,
        unitCostMinor: 120000,
        factorToBase: 12,
      ), 240000);
    });

    test('rounds to the canonical integer money scale', () {
      expect(calculateInventoryWriteOffCostMinor(
        quantityBase: 1,
        unitCostMinor: 100,
        factorToBase: 3,
      ), 33);
    });

    test('rounds combined FIFO allocations once per product adjustment line', () {
      final exactAllocations = <num>[1000 / 3, 1000 / 3, 1000 / 3];
      expect(calculateInventoryAdjustmentLineCostMinor(exactAllocations), 1000);
    });

    test('rejects empty, non-positive, or non-finite allocation totals', () {
      expect(() => calculateInventoryAdjustmentLineCostMinor([]), throwsArgumentError);
      expect(() => calculateInventoryAdjustmentLineCostMinor([0]), throwsArgumentError);
      expect(() => calculateInventoryAdjustmentLineCostMinor([double.nan]), throwsArgumentError);
    });

    test('rejects missing or invalid quantity, cost, and conversion factor', () {
      expect(() => calculateInventoryWriteOffCostMinor(
        quantityBase: 0, unitCostMinor: 100, factorToBase: 1,
      ), throwsArgumentError);
      expect(() => calculateInventoryWriteOffCostMinor(
        quantityBase: 1, unitCostMinor: 0, factorToBase: 1,
      ), throwsArgumentError);
      expect(() => calculateInventoryWriteOffCostMinor(
        quantityBase: 1, unitCostMinor: 100, factorToBase: 0,
      ), throwsArgumentError);
    });

    test('does not silently post a rounded zero-cost write-off', () {
      expect(() => calculateInventoryWriteOffCostMinor(
        quantityBase: 0.001, unitCostMinor: 1, factorToBase: 1000,
      ), throwsStateError);
    });
  });
}
