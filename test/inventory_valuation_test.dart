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

    test('rounds the product carrying-value delta, not the isolated allocation', () {
      expect(calculateInventoryAdjustmentLineCostMinor(
        inventoryValueBeforeMinor: 1000,
        allocationCostsMinor: [1000 / 3, 1000 / 3, 1000 / 3],
        increase: false,
      ), 1000);
    });

    test('matches rounded carrying values at a fractional boundary', () {
      // Before 1000.6 rounds to 1001; after a 0.4 shortage, 1000.2
      // rounds to 1000. The posted inventory reduction must therefore be 1.
      expect(calculateInventoryAdjustmentLineCostMinor(
        inventoryValueBeforeMinor: 1000.6,
        allocationCostsMinor: [0.4],
        increase: false,
      ), 1);
    });

    test('allows a quantity adjustment with no minor-unit carrying-value change', () {
      expect(calculateInventoryAdjustmentLineCostMinor(
        inventoryValueBeforeMinor: 1000.2,
        allocationCostsMinor: [0.1],
        increase: false,
      ), 0);
    });

    test('rejects empty, non-positive, non-finite, and excessive adjustments', () {
      expect(() => calculateInventoryAdjustmentLineCostMinor(
        inventoryValueBeforeMinor: 100,
        allocationCostsMinor: [],
        increase: false,
      ), throwsArgumentError);
      expect(() => calculateInventoryAdjustmentLineCostMinor(
        inventoryValueBeforeMinor: 100,
        allocationCostsMinor: [0],
        increase: false,
      ), throwsArgumentError);
      expect(() => calculateInventoryAdjustmentLineCostMinor(
        inventoryValueBeforeMinor: 100,
        allocationCostsMinor: [double.nan],
        increase: false,
      ), throwsArgumentError);
      expect(() => calculateInventoryAdjustmentLineCostMinor(
        inventoryValueBeforeMinor: 1,
        allocationCostsMinor: [2],
        increase: false,
      ), throwsStateError);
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
