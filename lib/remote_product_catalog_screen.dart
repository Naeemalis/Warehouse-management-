import 'package:flutter/material.dart';

import 'data/device_sync_service.dart';

/// Read-only product catalog rendered from the host response in memory.
/// It intentionally has no WmsDatabase dependency and performs no local writes.
class RemoteProductCatalogScreen extends StatefulWidget {
  const RemoteProductCatalogScreen({super.key, required this.language});

  final String language;

  @override
  State<RemoteProductCatalogScreen> createState() =>
      _RemoteProductCatalogScreenState();
}

class _RemoteProductCatalogScreenState extends State<RemoteProductCatalogScreen> {
  final TextEditingController _search = TextEditingController();
  bool _loading = false;
  String? _error;
  List<Map<String, Object?>> _products = [];
  List<Map<String, Object?>> _units = [];
  List<Map<String, Object?>> _aliases = [];
  String? _generatedAt;

  String tr(String ar, String en, String fr) =>
      widget.language == 'ar' ? ar : (widget.language == 'fr' ? fr : en);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final snapshot =
          await DeviceSyncService.instance.fetchRemoteProductCatalog();
      if (!mounted) return;
      setState(() {
        _products = List<Map<String, Object?>>.from(
          snapshot['products'] as List,
        );
        _units = List<Map<String, Object?>>.from(snapshot['units'] as List);
        _aliases = List<Map<String, Object?>>.from(snapshot['aliases'] as List);
        _generatedAt = snapshot['generated_at']?.toString();
      });
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<Map<String, Object?>> _unitsFor(String productUid) =>
      _units.where((row) => row['product_sync_uid'] == productUid).toList();

  List<String> _aliasesFor(String productUid) => _aliases
      .where((row) => row['product_sync_uid'] == productUid)
      .map((row) => row['alias']?.toString() ?? '')
      .where((value) => value.isNotEmpty)
      .toList();

  List<Map<String, Object?>> get _visibleProducts {
    final query = _search.text.trim().toLowerCase();
    if (query.isEmpty) return _products;
    return _products.where((product) {
      final uid = product['sync_uid']?.toString() ?? '';
      final values = <String>[
        product['name']?.toString() ?? '',
        product['code']?.toString() ?? '',
        product['category']?.toString() ?? '',
        product['base_unit_name']?.toString() ?? '',
        ..._aliasesFor(uid),
        ..._unitsFor(uid).map((unit) => unit['unit_name']?.toString() ?? ''),
      ];
      return values.any((value) => value.toLowerCase().contains(query));
    }).toList();
  }

  String _price(Object? value) {
    if (value == null) return '—';
    return (value as num).toString();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visibleProducts;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                tr('كتالوج منتجات المستودع', 'Warehouse product catalog',
                    'Catalogue des produits'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            IconButton(
              tooltip: tr('تحديث من المضيف', 'Refresh from host',
                  'Actualiser depuis l’hôte'),
              onPressed: _loading ? null : _load,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        Text(
          tr('عرض مباشر للبيانات المعتمدة من الهاتف الرئيسي. لا يتم حفظ نسخة أعمال على هذا الهاتف.',
              'Live read-only view of approved host products. No business copy is stored on this device.',
              'Vue en lecture seule des produits approuvés sur l’hôte. Aucune copie métier n’est stockée sur cet appareil.'),
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _search,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search),
            hintText: tr('ابحث بالاسم أو الرمز أو الوحدة',
                'Search name, code, or unit',
                'Rechercher nom, code ou unité'),
            isDense: true,
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 8),
        if (_loading) const LinearProgressIndicator(),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        if (!_loading && _error == null)
          Text(
            tr('عدد المنتجات: ', 'Products: ', 'Produits : ') +
                '${visible.length}',
            style: Theme.of(context).textTheme.labelMedium,
          ),
        if (_generatedAt != null)
          Text(
            tr('آخر قراءة من المضيف: ', 'Host snapshot: ',
                    'Instantané de l’hôte : ') +
                _generatedAt!,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        const SizedBox(height: 6),
        Expanded(
          child: _loading && _products.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : visible.isEmpty
                  ? Center(
                      child: Text(_error ??
                          tr('لا توجد منتجات مطابقة',
                              'No matching products', 'Aucun produit trouvé')),
                    )
                  : ListView.builder(
                      itemCount: visible.length,
                      itemBuilder: (context, index) {
                        final product = visible[index];
                        final uid = product['sync_uid']?.toString() ?? '';
                        final units = _unitsFor(uid);
                        final aliases = _aliasesFor(uid);
                        return Card(
                          margin: const EdgeInsets.symmetric(vertical: 4),
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  product['name']?.toString() ?? '',
                                  style: Theme.of(context).textTheme.titleSmall,
                                ),
                                const SizedBox(height: 4),
                                Wrap(
                                  spacing: 12,
                                  runSpacing: 4,
                                  children: [
                                    if ((product['code']?.toString() ?? '')
                                        .isNotEmpty)
                                      Text('${tr('الرمز', 'Code', 'Code')}: ${product['code']}'),
                                    if ((product['category']?.toString() ?? '')
                                        .isNotEmpty)
                                      Text('${tr('التصنيف', 'Category', 'Catégorie')}: ${product['category']}'),
                                    Text('${tr('وحدة الأساس', 'Base unit', 'Unité de base')}: ${product['base_unit_name'] ?? ''}'),
                                  ],
                                ),
                                if (units.isNotEmpty) ...[
                                  const Divider(height: 16),
                                  Text(tr('الوحدات والأسعار', 'Units and prices',
                                      'Unités et prix'),
                                      style: Theme.of(context).textTheme.labelMedium),
                                  const SizedBox(height: 4),
                                  ...units.map((unit) => Padding(
                                        padding: const EdgeInsets.symmetric(vertical: 2),
                                        child: Text(
                                          '${unit['unit_name'] ?? ''}  •  ×${unit['factor_to_base'] ?? ''}  •  ${tr('سعر البيع', 'Sale price', 'Prix de vente')}: ${_price(unit['sale_price_minor'])}'
                                          '${unit['is_purchase_unit'] == 1 ? '  •  ${tr('وحدة شراء', 'Purchase unit', 'Unité d’achat')}' : ''}',
                                        ),
                                      )),
                                ],
                                if (aliases.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 6),
                                    child: Text(
                                      '${tr('الأسماء البديلة', 'Aliases', 'Alias')}: ${aliases.join('، ')}',
                                      style: Theme.of(context).textTheme.bodySmall,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
        ),
      ],
    );
  }
}
