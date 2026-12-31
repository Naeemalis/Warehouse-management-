import 'package:flutter/material.dart';

import 'remote_documents_screen.dart';
import 'remote_inventory_status_screen.dart';
import 'remote_parties_screen.dart';
import 'remote_sales_screen.dart';
import 'remote_product_catalog_screen.dart';

/// Full navigation shell for a paired device.
///
/// Only the modules with host-backed repositories are mounted as operational
/// screens. Other modules remain visible but explicitly unavailable until
/// their host APIs and permission checks are implemented.
class RemoteWarehouseWorkspace extends StatelessWidget {
  const RemoteWarehouseWorkspace({
    super.key,
    required this.language,
    required this.employee,
    required this.bootstrap,
  });

  final String language;
  final Map<String, Object?> employee;
  final Map<String, Object?> bootstrap;

  String tr(String ar, String en, String fr) =>
      language == 'ar' ? ar : (language == 'fr' ? fr : en);

  @override
  Widget build(BuildContext context) {
    final modules = <_RemoteModule>[
      _RemoteModule(Icons.dashboard_outlined,
        tr('الرئيسية', 'Home', 'Accueil'), 'home'),
      _RemoteModule(Icons.inventory_2_outlined,
        tr('المنتجات', 'Products', 'Produits'), 'products'),
      _RemoteModule(Icons.warehouse_outlined,
        tr('المخزون', 'Inventory', 'Stock'), 'inventory'),
      _RemoteModule(Icons.receipt_long_outlined,
        tr('المستندات', 'Documents', 'Documents'), 'documents'),
      _RemoteModule(Icons.point_of_sale_outlined,
        tr('المبيعات', 'Sales', 'Ventes'), 'sales'),
      _RemoteModule(Icons.people_outline,
        tr('العملاء', 'Customers', 'Clients'), 'customers'),
      _RemoteModule(Icons.local_shipping_outlined,
        tr('الموردون', 'Suppliers', 'Fournisseurs'), 'suppliers'),
      _RemoteModule(Icons.move_to_inbox_outlined,
        tr('التوريد والصرف', 'Receiving & issuing', 'Réception et sortie'), 'movements'),
      _RemoteModule(Icons.assignment_return_outlined,
        tr('المرتجعات', 'Returns', 'Retours'), 'returns'),
      _RemoteModule(Icons.point_of_sale_outlined,
        tr('الصندوق', 'Cashbox', 'Caisse'), 'cashbox'),
      _RemoteModule(Icons.account_balance_outlined,
        tr('المالية والحسابات', 'Finance & accounting', 'Finance et comptabilité'), 'finance'),
      _RemoteModule(Icons.analytics_outlined,
        tr('التقارير', 'Reports', 'Rapports'), 'reports'),
      _RemoteModule(Icons.admin_panel_settings_outlined,
        tr('المستخدمون والصلاحيات', 'Users & permissions', 'Utilisateurs et accès'), 'users'),
      _RemoteModule(Icons.settings_outlined,
        tr('الإعدادات', 'Settings', 'Paramètres'), 'settings'),
    ];

    return DefaultTabController(
      length: modules.length,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: Theme.of(context).colorScheme.surface,
            child: TabBar(
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              tabs: modules.map((module) => Tab(
                icon: Icon(module.icon, size: 18),
                text: module.label,
              )).toList(),
            ),
          ),
          Expanded(
            child: TabBarView(
              children: modules.map((module) {
                switch (module.keyName) {
                  case 'home':
                    return _RemoteOverview(
                      language: language,
                      employee: employee,
                      bootstrap: bootstrap,
                    );
                  case 'products':
                    return RemoteProductCatalogScreen(language: language);
                  case 'inventory':
                    return RemoteInventoryStatusScreen(language: language);
                  case 'documents':
                    return RemoteDocumentsScreen(language: language);
                  case 'sales':
                    return RemoteSalesScreen(language: language);
                  case 'customers':
                  case 'suppliers':
                    return RemotePartiesScreen(language: language);
                  default:
                    return _UnavailableRemoteModule(
                      language: language,
                      module: module,
                    );
                }
              }).toList(),
            ),
          ),
        ],
      ),
    );
  }
}

class _RemoteModule {
  const _RemoteModule(this.icon, this.label, this.keyName);
  final IconData icon;
  final String label;
  final String keyName;
}

class _RemoteOverview extends StatelessWidget {
  const _RemoteOverview({
    required this.language,
    required this.employee,
    required this.bootstrap,
  });

  final String language;
  final Map<String, Object?> employee;
  final Map<String, Object?> bootstrap;

  String tr(String ar, String en, String fr) =>
      language == 'ar' ? ar : (language == 'fr' ? fr : en);

  @override
  Widget build(BuildContext context) {
    final counters = bootstrap['counters'] is Map
        ? Map<String, Object?>.from(bootstrap['counters'] as Map)
        : const <String, Object?>{};
    final labels = <String, String>{
      'active_products': tr('المنتجات النشطة', 'Active products', 'Produits actifs'),
      'pending_products': tr('منتجات بانتظار الاعتماد', 'Products pending approval', 'Produits en attente'),
      'pending_documents': tr('مستندات معلقة', 'Pending documents', 'Documents en attente'),
      'active_suppliers': tr('الموردون النشطون', 'Active suppliers', 'Fournisseurs actifs'),
      'active_customers': tr('العملاء النشطون', 'Active customers', 'Clients actifs'),
      'approved_documents': tr('المستندات المعتمدة', 'Approved documents', 'Documents approuvés'),
    };
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Card(
          child: ListTile(
            leading: const CircleAvatar(child: Icon(Icons.verified_user_outlined)),
            title: Text(employee['full_name']?.toString() ??
                employee['username']?.toString() ?? ''),
            subtitle: Text(tr(
              'جلسة موظف موثقة على الجهاز المضيف',
              'Authenticated employee session on the host',
              'Session employé authentifiée sur l’hôte',
            )),
          ),
        ),
        const SizedBox(height: 8),
        Text(tr('ملخص المستودع من المضيف', 'Warehouse overview from host',
          'Aperçu de l’entrepôt depuis l’hôte'),
          style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        ...labels.entries.map((entry) => Card(
          child: ListTile(
            dense: true,
            title: Text(entry.value),
            trailing: Text((counters[entry.key] ?? '—').toString(),
              style: Theme.of(context).textTheme.titleMedium),
          ),
        )),
        const SizedBox(height: 8),
        Text(tr(
          'هذه الأرقام تأتي من المضيف. لا تُنشأ قاعدة بيانات مستودع محلية على هذا الجهاز.',
          'These figures come from the host. This device does not create a local warehouse database.',
          'Ces chiffres proviennent de l’hôte. Cet appareil ne crée pas de base d’entrepôt locale.',
        ), style: Theme.of(context).textTheme.bodySmall),
      ],
    );
  }
}

class _UnavailableRemoteModule extends StatelessWidget {
  const _UnavailableRemoteModule({
    required this.language,
    required this.module,
  });

  final String language;
  final _RemoteModule module;

  String tr(String ar, String en, String fr) =>
      language == 'ar' ? ar : (language == 'fr' ? fr : en);

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 420),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(module.icon, size: 48, color: Theme.of(context).colorScheme.primary),
            const SizedBox(height: 12),
            Text(module.label, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 10),
            Text(
              tr(
                'القسم ظاهر ضمن النظام، لكن ربط قراءاته وعملياته بقاعدة بيانات المضيف لم يكتمل بعد. أبقيناه غير نشط حتى لا تُنفذ أي عملية على قاعدة محلية أو تؤثر في بيانات المستودع.',
                'This module is visible in the system, but its reads and operations are not yet connected to the host database. It remains inactive so no operation can run against a local database or affect warehouse data.',
                'Ce module est visible, mais ses lectures et opérations ne sont pas encore reliées à la base de l’hôte. Il reste inactif afin d’éviter toute opération sur une base locale ou toute altération des données.',
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            Chip(
              avatar: const Icon(Icons.cloud_sync_outlined, size: 18),
              label: Text(tr('بانتظار ربط خدمات المضيف',
                'Waiting for host services', 'En attente des services hôte')),
            ),
          ],
        ),
      ),
    ),
  );
}
