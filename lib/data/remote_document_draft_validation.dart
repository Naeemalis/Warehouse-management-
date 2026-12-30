/// Strict normalization for receipt expiry splits received over the device API.
/// Invalid supplied data is rejected; only an omitted or empty list defaults
/// to one unsplit quantity, matching the local document workflow.
List<Map<String, Object?>> normalizeRemoteExpirySplits({
  required Object? rawSplits,
  required num quantity,
}) {
  if (!quantity.isFinite || quantity <= 0) {
    throw ArgumentError('Document quantity must be positive and finite');
  }
  if (rawSplits == null || (rawSplits is List && rawSplits.isEmpty)) {
    return <Map<String, Object?>>[
      <String, Object?>{'quantity': quantity.toDouble(), 'expiry_date': null},
    ];
  }
  if (rawSplits is! List) {
    throw ArgumentError('Expiry splits must be a list');
  }
  return rawSplits.map((raw) {
    if (raw is! Map) throw ArgumentError('Invalid expiry split');
    final splitQuantity = raw['quantity'];
    final expiry = raw['expiry_date'];
    if (splitQuantity is! num || !splitQuantity.isFinite || splitQuantity <= 0) {
      throw ArgumentError('Expiry split quantity must be positive and finite');
    }
    if (expiry != null && !_isStrictDateOnly(expiry)) {
      throw ArgumentError('Expiry date must use YYYY-MM-DD');
    }
    return <String, Object?>{
      'quantity': splitQuantity.toDouble(),
      'expiry_date': expiry,
    };
  }).toList(growable: false);
}

bool _isStrictDateOnly(Object value) {
  if (value is! String || !RegExp(r'^\\d{4}-\\d{2}-\\d{2}$').hasMatch(value)) {
    return false;
  }
  final parsed = DateTime.tryParse(value);
  return parsed != null && parsed.year.toString().padLeft(4, '0') == value.substring(0, 4) &&
      parsed.month.toString().padLeft(2, '0') == value.substring(5, 7) &&
      parsed.day.toString().padLeft(2, '0') == value.substring(8, 10);
}
