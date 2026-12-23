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
int calculateInventoryAdjustmentLineCostMinor({
  required num inventoryValueBeforeMinor,
  required Iterable<num> allocationCostsMinor,
  required bool increase,
}) {
  if (!inventoryValueBeforeMinor.isFinite || inventoryValueBeforeMinor < 0) {
    throw ArgumentError.value(inventoryValueBeforeMinor, 'inventoryValueBeforeMinor');
  }
  var exactAdjustment = 0.0;
  var hasAllocation = false;
  for (final value in allocationCostsMinor) {
    if (!value.isFinite || value <= 0) {
      throw ArgumentError.value(value, 'allocationCostsMinor');
    }
    exactAdjustment += value.toDouble();
    hasAllocation = true;
  }
  if (!hasAllocation) {
    throw ArgumentError('At least one positive source-cost allocation is required');
  }
  final exactAfter = inventoryValueBeforeMinor.toDouble() +
      (increase ? exactAdjustment : -exactAdjustment);
  if (exactAfter < -0.000001) {
    throw StateError('Stock adjustment would make the inventory value negative');
  }
  final beforeMinor = inventoryValueBeforeMinor.round();
  final afterMinor = (exactAfter < 0 ? 0 : exactAfter).round();
  final postedDelta = increase
      ? afterMinor - beforeMinor
      : beforeMinor - afterMinor;
  if (postedDelta < 0) {
    throw StateError('Stock adjustment valuation is inconsistent with inventory carrying value');
  }
  // A valid quantity adjustment can have zero impact at the currency's
  // smallest unit. Keep the stock movement; omit a zero-value journal.
  return postedDelta;
}
