import 'package:flutter/material.dart';
import 'data/device_sync_service.dart';

/// Read-only customers and suppliers loaded from the authoritative host.
class RemotePartiesScreen extends StatefulWidget {
  const RemotePartiesScreen({super.key, required this.language});
  final String language;

  @override
  State<RemotePartiesScreen> createState() => _RemotePartiesScreenState();
}

class _RemotePartiesScreenState extends State<RemotePartiesScreen> {
  String _kind = 'customer';
  bool _loading = false;
  String? _error;
  String? _generatedAt;
  List<Map<String,Object?>> _parties = [];
  final TextEditingController _search = TextEditingController();

  String tr(String ar, String en, String fr) =>
      widget.language == 'ar' ? ar : (widget.language == 'fr' ? fr : en);

  Future<void> _load() async {
    if (_loading) return;
    setState(() { _loading = true; _error = null; });
    try {
      final result = await DeviceSyncService.instance.fetchRemotePartiesSnapshot(
        kind: _kind,
        search: _search.text,
      );
      if (!mounted) return;
      setState(() {
        _parties = List<Map<String,Object?>>.from(result['parties'] as List);
        _generatedAt = result['generated_at']?.toString();
      });
    } catch (error) {
      if (mounted) setState(() { _error = error.toString(); _parties = []; });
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
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SegmentedButton<String>(
        segments: [
          ButtonSegment(
            value: 'customer',
            label: Text(tr('العملاء', 'Customers', 'Clients')),
            icon: const Icon(Icons.people_outline),
          ),
          ButtonSegment(
            value: 'supplier',
            label: Text(tr('الموردون', 'Suppliers', 'Fournisseurs')),
            icon: const Icon(Icons.local_shipping_outlined),
          ),
        ],
        selected: {_kind},
        onSelectionChanged: _loading ? null : (value) {
          setState(() { _kind = value.first; _parties = []; });
          _load();
        },
      ),
      const SizedBox(height: 8),
      Row(children: [
        Expanded(child: TextField(
          controller: _search,
          textInputAction: TextInputAction.search,
          onSubmitted: (_) => _load(),
          decoration: InputDecoration(
            isDense: true,
            labelText: tr('بحث بالاسم أو الهاتف', 'Search name or phone', 'Rechercher nom ou téléphone'),
            prefixIcon: const Icon(Icons.search),
          ),
        )),
        IconButton(
          onPressed: _loading ? null : _load,
          tooltip: tr('بحث وتحديث', 'Search and refresh', 'Rechercher et actualiser'),
          icon: const Icon(Icons.refresh),
        ),
      ]),
      if (_generatedAt != null)
        Text('${tr('تحديث المضيف', 'Host snapshot', 'Instantané hôte')}: $_generatedAt',
          style: Theme.of(context).textTheme.bodySmall),
      if (_loading) const LinearProgressIndicator(),
      if (_error != null)
        Padding(
          padding: const EdgeInsets.all(8),
          child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ),
      Expanded(
        child: _loading && _parties.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : _parties.isEmpty
            ? Center(child: Text(_error ?? tr('لا توجد سجلات أو لا تملك صلاحية العرض', 'No records or view permission', 'Aucun enregistrement ou accès refusé')))
            : ListView.separated(
                itemCount: _parties.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final party = _parties[index];
                  final details = [
                    party['phone']?.toString(),
                    party['address']?.toString(),
                  ].where((value) => value != null && value.isNotEmpty).join(' • ');
                  return ListTile(
                    leading: Icon(_kind == 'customer'
                      ? Icons.person_outline : Icons.local_shipping_outlined),
                    title: Text(party['name']?.toString() ?? '—'),
                    subtitle: Text(details.isEmpty ? '—' : details),
                    isThreeLine: false,
                  );
                },
              ),
      ),
      Text(
        tr(
          'عرض مركزي من المضيف فقط. الإضافة والتعديل والدفعات وكشوف الحساب غير مفعّلة في هذه المرحلة.',
          'Host-backed read-only view. Create, edit, payments, and statements are not enabled in this stage.',
          'Consultation en lecture seule depuis l’hôte. Création, modification, paiements et relevés ne sont pas activés.',
        ),
        style: Theme.of(context).textTheme.bodySmall,
      ),
    ],
  );
}
