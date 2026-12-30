import 'package:flutter/material.dart';
import 'data/device_sync_service.dart';

/// Read-only document history from the authoritative host.
class RemoteDocumentsScreen extends StatefulWidget {
  const RemoteDocumentsScreen({super.key, required this.language});
  final String language;

  @override
  State<RemoteDocumentsScreen> createState() => _RemoteDocumentsScreenState();
}

class _RemoteDocumentsScreenState extends State<RemoteDocumentsScreen> {
  bool _loading = false;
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
        IconButton(onPressed: _loading ? null : _load,
          tooltip: tr('تحديث', 'Refresh', 'Actualiser'),
          icon: const Icon(Icons.refresh)),
      ]),
      Text(tr(
        'سجل قراءة من المضيف فقط. إنشاء المستندات واعتمادها غير متاحين من هذه الشاشة.',
        'Read-only host history. Creating or approving documents is not available here.',
        'Historique en lecture seule depuis l’hôte. La création et l’approbation ne sont pas disponibles ici.',
      ), style: Theme.of(context).textTheme.bodySmall),
      if (_generatedAt != null) Text(
        '${tr('آخر تحديث', 'Host snapshot', 'Instantané')}: $_generatedAt',
        style: Theme.of(context).textTheme.bodySmall),
      if (_loading) const LinearProgressIndicator(),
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
