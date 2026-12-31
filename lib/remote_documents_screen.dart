import 'package:flutter/material.dart';

import 'data/device_sync_service.dart';

/// Host-backed document history and receipt/issue draft entry.
/// All business reads and draft writes go to the authoritative host.
class RemoteDocumentsScreen extends StatefulWidget {
  const RemoteDocumentsScreen({super.key, required this.language});
  final String language;

  @override
  State<RemoteDocumentsScreen> createState() => _RemoteDocumentsScreenState();
}

class _RemoteDocumentsScreenState extends State<RemoteDocumentsScreen> {
  bool _loading = false;
  bool _creating = false;
  String? _error;
  String? _generatedAt;
  List<Map<String, Object?>> _documents = [];

  String tr(String ar, String en, String fr) =>
      widget.language == 'ar' ? ar : (widget.language == 'fr' ? fr : en);

  String _kind(String value) => switch (value) {
    'receipt' => tr('توريد', 'Receipt', 'Réception'),
    'issue' => tr('صرف', 'Issue', 'Sortie'),
    'return_in' => tr('مرتجع وارد', 'Return in', 'Retour entrant'),
    'return_out' => tr('مرتجع صادر', 'Return out', 'Retour sortant'),
    'transfer' => tr('تحويل', 'Transfer', 'Transfert'),
    'adjustment' => tr('تسوية', 'Adjustment', 'Ajustement'),
    _ => value,
  };

  String _status(String value) => switch (value) {
    'draft' => tr('مسودة', 'Draft', 'Brouillon'),
    'pending_approval' => tr('بانتظار الاعتماد', 'Pending approval', 'En attente'),
    'approved' => tr('معتمد', 'Approved', 'Approuvé'),
    'rejected' => tr('مرفوض', 'Rejected', 'Rejeté'),
    'cancelled' => tr('ملغى', 'Cancelled', 'Annulé'),
    _ => value,
  };

  Future<void> _load() async {
    if (_loading) return;
    setState(() { _loading = true; _error = null; });
    try {
      final result = await DeviceSyncService.instance.fetchRemoteDocumentsSnapshot();
      if (!mounted) return;
      setState(() {
        _documents = List<Map<String,Object?>>.from(result['documents'] as List);
        _generatedAt = result['generated_at']?.toString();
      });
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _quantity(Object? value) {
    final n = value is num ? value.toDouble() : double.tryParse('$value') ?? 0;
    return n == n.roundToDouble() ? n.toStringAsFixed(0) : n.toStringAsFixed(3);
  }

  String _idempotencyKey(String kind) =>
      '$kind-${DateTime.now().microsecondsSinceEpoch.toRadixString(16).padLeft(24, '0')}';

  Future<void> _createDraft(String kind) async {
    if (_creating || _loading) return;
    setState(() => _creating = true);
    try {
      final results = await Future.wait([
        DeviceSyncService.instance.fetchRemoteProductCatalog(),
        DeviceSyncService.instance.fetchRemotePartiesSnapshot(
          kind: kind == 'receipt' ? 'supplier' : 'customer',
          limit: 500,
        ),
      ]);
      if (!mounted) return;
      final catalog = results[0];
      final partySnapshot = results[1];
      final products = (catalog['products'] as List? ?? const [])
          .whereType<Map>()
          .map((row) => Map<String,Object?>.from(row))
          .toList();
      final units = (catalog['units'] as List? ?? const [])
          .whereType<Map>()
          .map((row) => Map<String,Object?>.from(row))
          .toList();
      final parties = (partySnapshot['parties'] as List? ?? const [])
          .whereType<Map>()
          .map((row) => Map<String,Object?>.from(row))
          .toList();
      if (products.isEmpty || parties.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr(
            'لا توجد منتجات أو أطراف نشطة في بيانات المضيف.',
            'The host has no active products or matching parties.',
            'Aucun produit actif ou partenaire correspondant sur l’hôte.',
          )),
        ));
        return;
      }

      String? partyUid = parties.first['sync_uid']?.toString();
      String? productUid = products.first['sync_uid']?.toString();
      String? unitName;
      final quantityController = TextEditingController(text: '1');
      final priceController = TextEditingController(text: '1');
      final expiryController = TextEditingController();
      List<Map<String,Object?>> unitsFor(String? uid) => units
          .where((row) => row['product_sync_uid'] == uid && row['is_active'] != 0)
          .toList();
      unitName = unitsFor(productUid).isEmpty
          ? null
          : unitsFor(productUid).first['unit_name']?.toString();

      final payload = await showDialog<Map<String,Object?>>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) {
            final availableUnits = unitsFor(productUid);
            if (unitName != null &&
                !availableUnits.any((row) => row['unit_name'] == unitName)) {
              unitName = availableUnits.isEmpty
                  ? null
                  : availableUnits.first['unit_name']?.toString();
            }
            return AlertDialog(
              title: Text(kind == 'receipt'
                  ? tr('مسودة سند توريد', 'Receipt draft', 'Brouillon de réception')
                  : tr('مسودة سند صرف', 'Issue draft', 'Brouillon de sortie')),
              content: SizedBox(
                width: 440,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      DropdownButtonFormField<String>(
                        value: partyUid,
                        isExpanded: true,
                        decoration: InputDecoration(labelText: kind == 'receipt'
                            ? tr('المورد', 'Supplier', 'Fournisseur')
                            : tr('العميل', 'Customer', 'Client')),
                        items: parties.map((row) => DropdownMenuItem(
                          value: row['sync_uid']?.toString(),
                          child: Text(row['name']?.toString() ?? ''),
                        )).toList(),
                        onChanged: (value) => setDialogState(() => partyUid = value),
                      ),
                      const SizedBox(height: 8),
                      DropdownButtonFormField<String>(
                        value: productUid,
                        isExpanded: true,
                        decoration: InputDecoration(labelText: tr('المنتج', 'Product', 'Produit')),
                        items: products.map((row) => DropdownMenuItem(
                          value: row['sync_uid']?.toString(),
                          child: Text(row['name']?.toString() ?? ''),
                        )).toList(),
                        onChanged: (value) => setDialogState(() {
                          productUid = value;
                          final nextUnits = unitsFor(value);
                          unitName = nextUnits.isEmpty
                              ? null
                              : nextUnits.first['unit_name']?.toString();
                        }),
                      ),
                      const SizedBox(height: 8),
                      DropdownButtonFormField<String>(
                        value: unitName,
                        isExpanded: true,
                        decoration: InputDecoration(labelText: tr('الوحدة', 'Unit', 'Unité')),
                        items: availableUnits.map((row) => DropdownMenuItem(
                          value: row['unit_name']?.toString(),
                          child: Text(row['unit_name']?.toString() ?? ''),
                        )).toList(),
                        onChanged: availableUnits.isEmpty
                            ? null
                            : (value) => setDialogState(() => unitName = value),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: quantityController,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(labelText: tr('الكمية', 'Quantity', 'Quantité')),
                      ),
                      if (kind == 'receipt') ...[
                        const SizedBox(height: 8),
                        TextField(
                          controller: priceController,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: tr('سعر الشراء بالوحدة الصغرى', 'Purchase price in minor units', 'Prix d’achat en unité mineure'),
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: expiryController,
                          decoration: InputDecoration(
                            labelText: tr('تاريخ الصلاحية (اختياري)', 'Expiry date (optional)', 'Date d’expiration (facultatif)'),
                            hintText: 'YYYY-MM-DD',
                          ),
                        ),
                      ],
                      const SizedBox(height: 8),
                      Text(tr(
                        'سيحفظ المضيف المستند كمسودة. لن يتغير رصيد المخزون أو الصندوق قبل الاعتماد.',
                        'The host saves this as a draft. Stock and cash balances do not change until approval.',
                        'L’hôte enregistre un brouillon. Le stock et la caisse ne changent pas avant approbation.',
                      ), style: Theme.of(context).textTheme.bodySmall),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: Text(tr('إلغاء', 'Cancel', 'Annuler')),
                ),
                FilledButton(
                  onPressed: partyUid == null || productUid == null || unitName == null
                      ? null
                      : () {
                          final quantity = double.tryParse(quantityController.text.trim());
                          final price = int.tryParse(priceController.text.trim());
                          final expiry = expiryController.text.trim();
                          if (quantity == null || !quantity.isFinite || quantity <= 0) return;
                          if (kind == 'receipt' && (price == null || price <= 0)) return;
                          if (kind == 'receipt' && expiry.isNotEmpty &&
                              !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(expiry)) return;
                          Navigator.pop(dialogContext, <String,Object?>{
                            'party_sync_uid': partyUid,
                            'lines': [
                              <String,Object?>{
                                'product_sync_uid': productUid,
                                'unit_name': unitName,
                                'quantity': quantity,
                                'unit_price_minor': kind == 'receipt' ? price : 0,
                                if (kind == 'receipt' && expiry.isNotEmpty)
                                  'expiry_splits': [
                                    <String,Object?>{
                                      'quantity': quantity,
                                      'expiry_date': expiry,
                                    },
                                  ],
                              },
                            ],
                          });
                        },
                  child: Text(tr('حفظ المسودة', 'Save draft', 'Enregistrer le brouillon')),
                ),
              ],
            );
          },
        ),
      );
      quantityController.dispose();
      priceController.dispose();
      expiryController.dispose();
      if (payload == null || !mounted) return;
      final saved = await DeviceSyncService.instance.createRemoteDocumentDraft(
        kind: kind,
        payload: payload,
        idempotencyKey: _idempotencyKey(kind),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('${tr('تم حفظ المسودة', 'Draft saved', 'Brouillon enregistré')}: ${saved['document_no']}'),
      ));
      await _load();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(error.toString())),
        );
      }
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
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(children: [
        Expanded(child: Text(tr('المستندات وحركاتها', 'Documents and history', 'Documents et historique'),
          style: Theme.of(context).textTheme.titleMedium)),
        IconButton(onPressed: _loading || _creating ? null : _load,
          tooltip: tr('تحديث', 'Refresh', 'Actualiser'),
          icon: const Icon(Icons.refresh)),
        IconButton(
          onPressed: _loading || _creating ? null : () => _createDraft('receipt'),
          tooltip: tr('سند توريد جديد', 'New receipt', 'Nouvelle réception'),
          icon: const Icon(Icons.add_box_outlined),
        ),
        IconButton(
          onPressed: _loading || _creating ? null : () => _createDraft('issue'),
          tooltip: tr('سند صرف جديد', 'New issue', 'Nouvelle sortie'),
          icon: const Icon(Icons.outbox_outlined),
        ),
      ]),
      Text(tr(
        'سجل المستندات من المضيف. إنشاء مسودات التوريد والصرف متاح؛ الاعتماد وترحيل المخزون يظلان على المضيف وفق الصلاحيات.',
        'Document history from the host. Receipt and issue drafts can be created; approval and stock posting remain host-controlled.',
        'Historique des documents depuis l’hôte. Les brouillons de réception et de sortie sont possibles ; l’approbation et le mouvement de stock restent contrôlés par l’hôte.',
      ), style: Theme.of(context).textTheme.bodySmall),
      if (_generatedAt != null) Text(
        '${tr('آخر تحديث', 'Host snapshot', 'Instantané')}: $_generatedAt',
        style: Theme.of(context).textTheme.bodySmall),
      if (_loading || _creating) const LinearProgressIndicator(),
      if (_error != null) Padding(
        padding: const EdgeInsets.all(8),
        child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
      ),
      Expanded(
        child: _loading && _documents.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : _documents.isEmpty
            ? Center(child: Text(_error ?? tr('لا توجد مستندات', 'No documents', 'Aucun document')))
            : ListView.builder(
                itemCount: _documents.length,
                itemBuilder: (context, index) {
                  final doc = _documents[index];
                  final lines = (doc['lines'] as List? ?? const [])
                    .whereType<Map>().map((e) => Map<String,Object?>.from(e)).toList();
                  final history = (doc['approval_history'] as List? ?? const [])
                    .whereType<Map>().map((e) => Map<String,Object?>.from(e)).toList();
                  return Card(
                    margin: const EdgeInsets.symmetric(vertical: 4),
                    child: ExpansionTile(
                      title: Text(doc['document_no']?.toString() ?? '—',
                        style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text('${_kind(doc['kind']?.toString() ?? '')} • ${_status(doc['status']?.toString() ?? '')}'),
                      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      children: [
                        Align(alignment: AlignmentDirectional.centerStart,
                          child: Text('${tr('الطرف', 'Party', 'Partie')}: ${doc['party_name_snapshot'] ?? '—'}')),
                        if ((doc['notes']?.toString() ?? '').isNotEmpty)
                          Align(alignment: AlignmentDirectional.centerStart,
                            child: Text('${tr('ملاحظات', 'Notes', 'Notes')}: ${doc['notes']}')),
                        const Divider(),
                        Align(alignment: AlignmentDirectional.centerStart,
                          child: Text(tr('تفاصيل الأصناف', 'Line items', 'Articles'),
                            style: const TextStyle(fontWeight: FontWeight.bold))),
                        if (lines.isEmpty) Align(alignment: AlignmentDirectional.centerStart,
                          child: Text(tr('لا توجد تفاصيل', 'No lines', 'Aucune ligne'))),
                        for (final line in lines)
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text(line['product_name_snapshot']?.toString() ?? ''),
                            subtitle: Text('${_quantity(line['entered_quantity'])} ${line['unit_name_snapshot'] ?? ''}'),
                            trailing: Text('${tr('الأساس', 'Base', 'Base')}: ${_quantity(line['base_quantity'])}'),
                          ),
                        if (history.isNotEmpty) ...[
                          const Divider(),
                          Align(alignment: AlignmentDirectional.centerStart,
                            child: Text(tr('سجل الاعتماد', 'Approval history', 'Historique d’approbation'),
                              style: const TextStyle(fontWeight: FontWeight.bold))),
                          for (final event in history)
                            ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              title: Text('${event['action'] ?? ''} • ${event['actor_name_snapshot'] ?? ''}'),
                              subtitle: Text('${event['created_at'] ?? ''}${(event['notes']?.toString() ?? '').isEmpty ? '' : ' • ${event['notes']}'}'),
                            ),
                        ],
                      ],
                    ),
                  );
                },
              ),
      ),
    ],
  );
}
