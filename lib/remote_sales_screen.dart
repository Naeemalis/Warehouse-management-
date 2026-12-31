import 'package:flutter/material.dart';

import 'data/device_sync_service.dart';

/// Read-only sales invoices sourced exclusively from the authoritative host.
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
      final result =
          await DeviceSyncService.instance.fetchRemoteDocumentsSnapshot(limit: 200);
      final documents = (result['documents'] as List? ?? const [])
          .whereType<Map>()
          .map((row) => Map<String, Object?>.from(row))
          .where((row) => row['kind'] == 'issue' && row['document_type'] == 'sale')
          .toList();
      if (!mounted) return;
      setState(() {
        _sales = documents;
        _generatedAt = result['generated_at']?.toString();
      });
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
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
              'سجل فواتير البيع المعتمدة والمسودات من المضيف. هذه الشاشة للعرض فقط؛ إنشاء الفاتورة واعتمادها غير متاحين بعد على الجهاز التابع.',
              'Sales invoice history from the host. This view is read-only; creating and approving sales invoices is not yet enabled on paired devices.',
              'Historique des ventes depuis l’hôte. Cette vue est en lecture seule ; la création et l’approbation ne sont pas encore disponibles sur les appareils associés.',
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
