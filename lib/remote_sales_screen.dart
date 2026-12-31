import 'package:flutter/material.dart';

import 'data/device_sync_service.dart';

/// Sales invoice history and draft creation, sourced exclusively from the host.
class RemoteSalesScreen extends StatefulWidget {
  const RemoteSalesScreen({super.key, required this.language});

  final String language;

  @override
  State<RemoteSalesScreen> createState() => _RemoteSalesScreenState();
}

class _RemoteSalesScreenState extends State<RemoteSalesScreen> {
  bool _loading = false;
  String? _error;
  String? _generatedAt;
  String _query = '';
  List<Map<String, Object?>> _sales = [];
  List<Map<String, Object?>> _customers = [];
  List<Map<String, Object?>> _products = [];
  List<Map<String, Object?>> _units = [];
  bool _creating = false;

  String tr(String ar, String en, String fr) =>
      widget.language == 'ar' ? ar : (widget.language == 'fr' ? fr : en);

  String _status(String value) => switch (value) {
    'draft' => tr('مسودة', 'Draft', 'Brouillon'),
    'pending_approval' => tr('بانتظار الاعتماد', 'Pending approval', 'En attente'),
    'approved' => tr('معتمد', 'Approved', 'Approuvé'),
    'rejected' => tr('مرفوض', 'Rejected', 'Rejeté'),
    'cancelled' => tr('ملغى', 'Cancelled', 'Annulé'),
    _ => value,
  };

  String _quantity(Object? value) {
    final number = value is num ? value.toDouble() : double.tryParse('$value') ?? 0;
    return number == number.roundToDouble()
        ? number.toStringAsFixed(0)
        : number.toStringAsFixed(3);
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait([
        DeviceSyncService.instance.fetchRemoteDocumentsSnapshot(limit: 200),
        DeviceSyncService.instance.fetchRemoteProductCatalog(),
        DeviceSyncService.instance.fetchRemotePartiesSnapshot(kind: 'customer'),
      ]);
      final result = results[0];
      final catalog = results[1];
      final parties = results[2];
      final documents = (result['documents'] as List? ?? const [])
          .whereType<Map>()
          .map((row) => Map<String, Object?>.from(row))
          .where((row) => row['kind'] == 'issue' && row['document_type'] == 'sale')
          .toList();
      if (!mounted) return;
      setState(() {
        _sales = documents;
        _products = List<Map<String, Object?>>.from(catalog['products'] as List);
        _units = List<Map<String, Object?>>.from(catalog['units'] as List);
        _customers = List<Map<String, Object?>>.from(parties['parties'] as List);
        _generatedAt = result['generated_at']?.toString();
      });
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }


  Future<void> _createSaleDraft() async {
    if (_creating) return;
    if (_customers.isEmpty || _products.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(tr('لا توجد بيانات عملاء أو منتجات من المضيف.',
          'No customers or products are available from the host.',
          'Aucun client ou produit disponible depuis l’hôte.')),
      ));
      return;
    }
    String? customer = _customers.first['sync_uid']?.toString();
    String? product = _products.first['sync_uid']?.toString();
    String? unit;
    final qty = TextEditingController(text: '1');
    final payload = await showDialog<Map<String,Object?>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final availableUnits = _units.where(
            (x) => x['product_sync_uid'] == product).toList();
          unit ??= availableUnits.isEmpty ? null :
              availableUnits.first['unit_name']?.toString();
          return AlertDialog(
            title: Text(tr('مسودة فاتورة بيع','Sales invoice draft','Brouillon de vente')),
            content: SizedBox(width: 420, child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  value: customer, isExpanded: true,
                  decoration: InputDecoration(labelText: tr('العميل','Customer','Client')),
                  items: _customers.map((x) => DropdownMenuItem(
                    value: x['sync_uid']?.toString(),
                    child: Text(x['name']?.toString() ?? ''),
                  )).toList(),
                  onChanged: (v) => setDialogState(() => customer = v),
                ),
                DropdownButtonFormField<String>(
                  value: product, isExpanded: true,
                  decoration: InputDecoration(labelText: tr('المنتج','Product','Produit')),
                  items: _products.map((x) => DropdownMenuItem(
                    value: x['sync_uid']?.toString(),
                    child: Text(x['name']?.toString() ?? ''),
                  )).toList(),
                  onChanged: (v) => setDialogState(() {
                    product = v;
                    final units = _units.where((x) => x['product_sync_uid'] == v).toList();
                    unit = units.isEmpty ? null : units.first['unit_name']?.toString();
                  }),
                ),
                DropdownButtonFormField<String>(
                  value: unit, isExpanded: true,
                  decoration: InputDecoration(labelText: tr('الوحدة','Unit','Unité')),
                  items: availableUnits.map((x) => DropdownMenuItem(
                    value: x['unit_name']?.toString(),
                    child: Text(x['unit_name']?.toString() ?? ''),
                  )).toList(),
                  onChanged: availableUnits.isEmpty ? null :
                    (v) => setDialogState(() => unit = v),
                ),
                TextField(controller: qty,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(labelText: tr('الكمية','Quantity','Quantité'))),
                const SizedBox(height: 8),
                Text(tr('يحدد المضيف سعر الوحدة. تحفظ الفاتورة كمسودة ولا تخصم المخزون قبل الاعتماد.',
                  'The host sets the unit price. The invoice remains a draft and does not reduce stock before approval.',
                  'L’hôte définit le prix unitaire. La facture reste un brouillon sans sortie de stock avant approbation.')),
              ],
            )),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext),
                child: Text(tr('إلغاء','Cancel','Annuler'))),
              FilledButton(
                onPressed: customer == null || product == null || unit == null
                    ? null : () {
                  final value = double.tryParse(qty.text.trim());
                  if (value == null || !value.isFinite || value <= 0) return;
                  Navigator.pop(dialogContext, <String,Object?>{
                    'party_sync_uid': customer,
                    'lines': [{
                      'product_sync_uid': product,
                      'unit_name': unit,
                      'quantity': value,
                      'unit_price_minor': 0,
                    }],
                  });
                },
                child: Text(tr('حفظ المسودة','Save draft','Enregistrer le brouillon')),
              ),
            ],
          );
        },
      ),
    );
    qty.dispose();
    if (payload == null || !mounted) return;
    setState(() => _creating = true);
    try {
      final stamp = DateTime.now().microsecondsSinceEpoch;
      final saved = await DeviceSyncService.instance.createRemoteDocumentDraft(
        kind: 'sale', payload: payload,
        idempotencyKey: 'sale-${stamp}-${stamp.toString().length}',
      );
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('${tr('تم حفظ المسودة','Draft saved','Brouillon enregistré')}: ${saved['document_no']}'),
      ));
      await _load();
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error.toString())));
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final query = _query.trim().toLowerCase();
    final visible = _sales.where((sale) {
      if (query.isEmpty) return true;
      return (sale['document_no']?.toString().toLowerCase().contains(query) ?? false) ||
          (sale['party_name_snapshot']?.toString().toLowerCase().contains(query) ?? false);
    }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [
          Expanded(
            child: Text(
              tr('فواتير المبيعات', 'Sales invoices', 'Factures de vente'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          IconButton(
            onPressed: _loading ? null : _load,
            tooltip: tr('تحديث من المضيف', 'Refresh from host', 'Actualiser depuis l’hôte'),
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            onPressed: _loading || _creating ? null : _createSaleDraft,
            tooltip: tr('فاتورة بيع جديدة', 'New sales invoice', 'Nouvelle vente'),
            icon: const Icon(Icons.add_shopping_cart),
          ),
        ]),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: TextField(
            onChanged: (value) => setState(() => _query = value),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: tr('رقم الفاتورة أو اسم العميل', 'Invoice number or customer', 'Numéro ou client'),
              isDense: true,
              border: const OutlineInputBorder(),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 4),
          child: Text(
            tr(
              'سجل فواتير البيع من المضيف. يمكنك إنشاء مسودة بيع؛ الاعتماد وترحيل المخزون والحسابات يخضع لصلاحيات المضيف.',
              'Sales history from the host. You can create a sales draft; approval and stock/accounting posting remain governed by host permissions.',
              'Historique des ventes depuis l’hôte. Vous pouvez créer un brouillon ; l’approbation et la comptabilisation restent soumises aux droits de l’hôte.',
            ),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
        if (_generatedAt != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text(
              '${tr('آخر تحديث', 'Host snapshot', 'Instantané hôte')}: $_generatedAt',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        if (_loading) const LinearProgressIndicator(),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        Expanded(
          child: _loading && _sales.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : visible.isEmpty
                  ? Center(
                      child: Text(
                        _error ??
                            tr('لا توجد فواتير مبيعات', 'No sales invoices', 'Aucune facture de vente'),
                      ),
                    )
                  : ListView.builder(
                      itemCount: visible.length,
                      itemBuilder: (context, index) {
                        final sale = visible[index];
                        final lines = (sale['lines'] as List? ?? const [])
                            .whereType<Map>()
                            .map((line) => Map<String, Object?>.from(line))
                            .toList();
                        return Card(
                          margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                          child: ExpansionTile(
                            title: Text(
                              sale['document_no']?.toString() ?? '—',
                              style: const TextStyle(fontWeight: FontWeight.w600),
                            ),
                            subtitle: Text(
                              '${sale['party_name_snapshot'] ?? '—'} • ${_status(sale['status']?.toString() ?? '')}',
                            ),
                            childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                            children: [
                              Align(
                                alignment: AlignmentDirectional.centerStart,
                                child: Text(
                                  '${tr('التاريخ', 'Date', 'Date')}: ${sale['created_at'] ?? '—'}',
                                ),
                              ),
                              const Divider(),
                              for (final line in lines)
                                ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  title: Text(line['product_name_snapshot']?.toString() ?? ''),
                                  subtitle: Text(
                                    '${_quantity(line['entered_quantity'])} ${line['unit_name_snapshot'] ?? ''}',
                                  ),
                                  trailing: Text(
                                    '${line['unit_price_minor'] ?? 0}',
                                    style: Theme.of(context).textTheme.bodyMedium,
                                  ),
                                ),
                              if (lines.isEmpty)
                                Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: Text(tr('لا توجد أصناف', 'No items', 'Aucun article')),
                                ),
                            ],
                          ),
                        );
                      },
                    ),
        ),
      ],
    );
  }
}
