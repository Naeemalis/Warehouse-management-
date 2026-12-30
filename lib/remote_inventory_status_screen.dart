import 'package:flutter/material.dart';
import 'data/device_sync_service.dart';

/// Read-only inventory view backed exclusively by the authoritative host.
class RemoteInventoryStatusScreen extends StatefulWidget {
  const RemoteInventoryStatusScreen({super.key, required this.language});
  final String language;

  @override
  State<RemoteInventoryStatusScreen> createState() => _RemoteInventoryStatusScreenState();
}

class _RemoteInventoryStatusScreenState extends State<RemoteInventoryStatusScreen> {
  final TextEditingController _search = TextEditingController();
  bool _loading = false;
  String? _error;
  String? _generatedAt;
  List<Map<String, Object?>> _items = [];

  String tr(String ar, String en, String fr) =>
      widget.language == 'ar' ? ar : (widget.language == 'fr' ? fr : en);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() { _loading = true; _error = null; });
    try {
      final snapshot = await DeviceSyncService.instance.fetchRemoteInventorySnapshot();
      if (!mounted) return;
      setState(() {
        _items = List<Map<String, Object?>>.from(snapshot['inventory'] as List);
        _generatedAt = snapshot['generated_at']?.toString();
      });
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  double _number(Object? value) =>
      value is num ? value.toDouble() : double.tryParse(value?.toString() ?? '') ?? 0;

  String _quantity(double value) =>
      value == value.roundToDouble() ? value.toStringAsFixed(0) : value.toStringAsFixed(3);

  List<Map<String, Object?>> get _visibleItems {
    final query = _search.text.trim().toLowerCase();
    if (query.isEmpty) return _items;
    return _items.where((item) => [
      item['name']?.toString() ?? '',
      item['code']?.toString() ?? '',
      item['category']?.toString() ?? '',
      item['base_unit_name']?.toString() ?? '',
    ].any((value) => value.toLowerCase().contains(query))).toList();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visibleItems;
    final lowStock = _items.where((item) =>
      _number(item['available_base']) <= _number(item['min_stock_base'])).length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [
          Expanded(child: Text(tr('أرصدة المخزون من المضيف', 'Host inventory balances', 'Stocks depuis l’hôte'),
            style: Theme.of(context).textTheme.titleMedium)),
          IconButton(tooltip: tr('تحديث', 'Refresh', 'Actualiser'),
            onPressed: _loading ? null : _load, icon: const Icon(Icons.refresh)),
        ]),
        Text(tr(
          'قراءة مباشرة من قاعدة بيانات الهاتف المضيف. لا تُحفظ أرصدة محلية على هذا الجهاز.',
          'Live read from the host database. No stock balances are stored locally on this device.',
          'Lecture directe de la base hôte. Aucun stock métier n’est enregistré localement.',
        ), style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 8),
        TextField(
          controller: _search,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search),
            hintText: tr('ابحث عن منتج', 'Search products', 'Rechercher des produits'),
            isDense: true, border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 8),
        if (_loading) const LinearProgressIndicator(),
        if (_error != null) Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ),
        if (_error == null && !_loading) Wrap(spacing: 16, children: [
          Text('${tr('الأصناف', 'Items', 'Articles')}: ${_items.length}'),
          Text('${tr('تحت الحد الأدنى', 'At/below minimum', 'Au seuil/minimum')}: $lowStock'),
        ]),
        if (_generatedAt != null) Text(
          '${tr('آخر تحديث', 'Host snapshot', 'Instantané')}: $_generatedAt',
          style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 6),
        Expanded(
          child: _loading && _items.isEmpty
            ? const Center(child: CircularProgressIndicator())
            : visible.isEmpty
              ? Center(child: Text(_error ?? tr('لا توجد بيانات مخزون', 'No inventory data', 'Aucune donnée de stock')))
              : ListView.builder(
                  itemCount: visible.length,
                  itemBuilder: (context, index) {
                    final item = visible[index];
                    final available = _number(item['available_base']);
                    final minimum = _number(item['min_stock_base']);
                    final low = available <= minimum;
                    final color = low ? Theme.of(context).colorScheme.error : Theme.of(context).colorScheme.primary;
                    return Card(
                      margin: const EdgeInsets.symmetric(vertical: 4),
                      child: ListTile(
                        title: Text(item['name']?.toString() ?? ''),
                        subtitle: Text([
                          if ((item['code']?.toString() ?? '').isNotEmpty)
                            '${tr('الرمز', 'Code', 'Code')}: ${item['code']}',
                          if ((item['category']?.toString() ?? '').isNotEmpty)
                            '${tr('التصنيف', 'Category', 'Catégorie')}: ${item['category']}',
                          '${tr('الحد الأدنى', 'Minimum', 'Minimum')}: ${_quantity(minimum)}',
                        ].join('  •  ')),
                        trailing: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(_quantity(available), style: Theme.of(context).textTheme.titleMedium?.copyWith(color: color, fontWeight: FontWeight.bold)),
                            Text(item['base_unit_name']?.toString() ?? '', style: Theme.of(context).textTheme.bodySmall),
                          ],
                        ),
                        isThreeLine: true,
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
