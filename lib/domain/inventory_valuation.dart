/// Values a write-off from the original receipt-line unit cost.
///
/// [unitCostMinor] is the cost per entered receipt unit, while
/// [factorToBase] is the number of base units in that receipt unit.
int calculateInventoryWriteOffCostMinor({
  required num quantityBase,
  required num unitCostMinor,
  required num factorToBase,
}) {
  if (!quantityBase.isFinite || quantityBase <= 0) {
    throw ArgumentError.value(quantityBase, 'quantityBase');
  }
  if (!unitCostMinor.isFinite || unitCostMinor <= 0) {
    throw ArgumentError.value(unitCostMinor, 'unitCostMinor');
  }
  if (!factorToBase.isFinite || factorToBase <= 0) {
    throw ArgumentError.value(factorToBase, 'factorToBase');
  }
  final cost = quantityBase * unitCostMinor / factorToBase;
  final rounded = cost.round();
  if (rounded <= 0) {
    throw StateError('Calculated write-off cost is zero; review the batch cost');
  }
  return rounded;
}


/// Rounds exact source-cost allocations once per product adjustment line.
/// Inventory reports apply the same product-level aggregation before
/// converting the carrying value to the canonical integer minor-unit scale.
int calculateInventoryAdjustmentLineCostMinor(Iterable<num> allocationCostsMinor) {
  var exactTotal = 0.0;
  var hasAllocation = false;
  for (final value in allocationCostsMinor) {
    if (!value.isFinite || value <= 0) {
      throw ArgumentError.value(value, 'allocationCostsMinor');
    }
    exactTotal += value.toDouble();
    hasAllocation = true;
  }
  if (!hasAllocation) {
    throw ArgumentError('At least one positive source-cost allocation is required');
  }
  final rounded = exactTotal.round();
  if (rounded <= 0) {
    throw StateError('Calculated adjustment cost is zero; review the source cost');
  }
  return rounded;
}
