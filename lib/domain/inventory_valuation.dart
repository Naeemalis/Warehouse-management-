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
