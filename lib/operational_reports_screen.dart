import 'dart:convert';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'data/wms_database.dart';

class OperationalReportsScreen extends StatefulWidget {
  const OperationalReportsScreen({super.key, required this.language});
  final String language;
  @override
  State<OperationalReportsScreen> createState() => _OperationalReportsScreenState();
}

class _OperationalReportsScreenState extends State<OperationalReportsScreen> {
  final WmsDatabase _wms = WmsDatabase.instance;
  String _report = 'inventory';
  String _period = 'daily';
  DateTime _date = DateTime.now();
  bool _loading = false;
  List<Map<String, Object?>> _rows = [];
  bool get _rtl => widget.language == 'ar';
  String tr(String ar, String en, String fr) =>
      widget.language == 'ar' ? ar : (widget.language == 'fr' ? fr : en);
  DateTime get _from => _period == 'monthly'
      ? DateTime(_date.year, _date.month)
      : DateTime(_date.year, _date.month, _date.day);
  DateTime get _until => _period == 'monthly'
      ? DateTime(_date.year, _date.month + 1)
      : DateTime(_date.year, _date.month, _date.day + 1);

  String get _title => switch (_report) {
    'issues' => tr('تقرير المنصرف','Issued goods report','Rapport des sorties'),
    'sales' => tr('تقرير المبيعات','Sales report','Rapport des ventes'),
    'receipts' => tr('تقرير المستلم','Received goods report','Rapport des réceptions'),
    _ => tr('تقرير الجرد والمخزون','Inventory report','Rapport d’inventaire'),
  };

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    setState(() => _loading = true);
    final db = await _wms.database;
    final from = _from.toIso8601String();
    final until = _until.toIso8601String();
    List<Map<String, Object?>> rows;
    if (_report == 'inventory') {
      rows = await db.rawQuery('''
        SELECT p.id,p.name AS product_name,p.base_unit_name AS unit_name,
          COALESCE(SUM(CASE WHEN m.direction='IN' THEN m.quantity_base
            WHEN m.direction='OUT' THEN -m.quantity_base ELSE 0 END),0) AS balance_base,
          COALESCE(SUM(CASE WHEN d.kind='receipt' AND m.created_at>=? AND m.created_at<? THEN m.quantity_base ELSE 0 END),0) AS received_base,
          COALESCE(SUM(CASE WHEN d.kind='issue' AND d.document_type='standard' AND m.created_at>=? AND m.created_at<? THEN m.quantity_base ELSE 0 END),0) AS issued_base,
          COALESCE(SUM(CASE WHEN d.kind='issue' AND d.document_type='sale' AND m.created_at>=? AND m.created_at<? THEN m.quantity_base ELSE 0 END),0) AS sold_base
        FROM products p
        LEFT JOIN stock_movements m ON m.product_id=p.id
        LEFT JOIN documents d ON d.id=m.document_id AND d.status='approved'
        WHERE p.is_active=1
        GROUP BY p.id,p.name,p.base_unit_name ORDER BY p.name COLLATE NOCASE
      ''',[from,until,from,until,from,until]);
    } else {
      final kind = _report == 'receipts' ? 'receipt' : 'issue';
      final type = _report == 'issues' ? "AND d.document_type='standard'"
          : (_report == 'sales' ? "AND d.document_type='sale'" : '');
      rows = await db.rawQuery('''
        SELECT p.id AS product_id,l.product_name_snapshot AS product_name,
          l.unit_name_snapshot AS unit_name,SUM(l.entered_quantity) AS quantity,
          SUM(l.base_quantity) AS quantity_base,
          SUM(l.entered_quantity*l.unit_price_minor) AS total_minor,
          COUNT(DISTINCT d.id) AS document_count
        FROM stock_movements m
        JOIN documents d ON d.id=m.document_id
        JOIN document_lines l ON l.id=m.document_line_id
        JOIN products p ON p.id=m.product_id
        WHERE d.status='approved' AND d.kind=? $type
          AND m.created_at>=? AND m.created_at<?
        GROUP BY p.id,l.product_name_snapshot,l.unit_name_snapshot
        ORDER BY l.product_name_snapshot COLLATE NOCASE,l.unit_name_snapshot
      ''',[kind,from,until]);
    }
    if (!mounted) return;
    setState(() { _rows = rows; _loading = false; });
  }

  Future<void> _chooseDate() async {
    final value = await showDatePicker(context:context,initialDate:_date,
      firstDate:DateTime(2000),lastDate:DateTime(2100));
    if (value == null) return;
    setState(() => _date = value);
    await _load();
  }

  String numText(Object? value) {
    final n = (value as num?)?.toDouble() ?? 0;
    return n.toStringAsFixed(n == n.roundToDouble() ? 0 : 3);
  }

  String moneyText(Object? value) =>
      (((value as num?)?.toDouble() ?? 0) / 100).toStringAsFixed(2);

  List<String> get headers => _report == 'inventory'
    ? [tr('الصنف','Product','Produit'),tr('الرصيد الحالي','Current balance','Solde actuel'),
       tr('المستلم','Received','Reçu'),tr('المنصرف','Issued','Sorties'),
       tr('المباع','Sold','Vendu'),tr('الوحدة','Unit','Unité')]
    : [tr('الصنف','Product','Produit'),tr('الكمية','Quantity','Quantité'),
       tr('الوحدة','Unit','Unité'),tr('كمية الأساس','Base quantity','Quantité de base'),
       tr('القيمة','Value','Valeur'),tr('عدد الفواتير','Documents','Documents')];

  List<List<String>> get csvData => _rows.map((r) => _report == 'inventory'
    ? ['\${r['product_name']}','\${numText(r['balance_base'])}',
       '\${numText(r['received_base'])}','\${numText(r['issued_base'])}',
       '\${numText(r['sold_base'])}','\${r['unit_name']}']
    : ['\${r['product_name']}','\${numText(r['quantity'])}','\${r['unit_name']}',
       '\${numText(r['quantity_base'])}','\${moneyText(r['total_minor'])}',
       '\${r['document_count']}']).toList();

  Future<void> _export() async {
    final data = <List<String>>[
      [_title],
      [tr('من','From','Du'),DateFormat('yyyy-MM-dd').format(_from)],
      [tr('إلى','To','Au'),DateFormat('yyyy-MM-dd').format(_until.subtract(const Duration(days:1)))],
      headers,
      ...csvData,
    ];
    final csv = '\uFEFF' + data.map((row) =>
      row.map((v) => '"\${v.replaceAll('"','""')}"').join(',')).join('\r\n');
    await FilePicker.platform.saveFile(
      dialogTitle:tr('حفظ التقرير','Save report','Enregistrer le rapport'),
      fileName:'naeemsoft_\${_report}_\${DateFormat('yyyyMMdd').format(_from)}.csv',
      bytes:Uint8List.fromList(utf8.encode(csv)),
    );
  }

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection:_rtl ? TextDirection.rtl : TextDirection.ltr,
    child:Scaffold(
      appBar:AppBar(title:Text(tr('التقارير التشغيلية','Operational reports','Rapports opérationnels')),
        actions:[IconButton(onPressed:_rows.isEmpty ? null : _export,
          tooltip:tr('تصدير Excel','Export for Excel','Exporter pour Excel'),
          icon:const Icon(Icons.file_download_outlined))]),
      body:Column(children:[
        Padding(padding:const EdgeInsets.all(12),child:Column(children:[
          DropdownButtonFormField<String>(
            value:_report,
            decoration:InputDecoration(labelText:tr('نوع التقرير','Report type','Type de rapport')),
            items:[
              DropdownMenuItem(value:'inventory',child:Text(tr('الجرد والمخزون','Inventory / stock','Inventaire / stock'))),
              DropdownMenuItem(value:'issues',child:Text(tr('المنصرف','Issued goods','Sorties'))),
              DropdownMenuItem(value:'sales',child:Text(tr('المباع','Sold goods','Ventes'))),
              DropdownMenuItem(value:'receipts',child:Text(tr('المستلم / التوريد','Received / receipts','Réceptions'))),
            ],
            onChanged:(v){if(v!=null){setState(()=>_report=v);_load();}},
          ),
          const SizedBox(height:10),
          Row(children:[
            Expanded(child:SegmentedButton<String>(
              segments:[
                ButtonSegment(value:'daily',label:Text(tr('يومي','Daily','Journalier'))),
                ButtonSegment(value:'monthly',label:Text(tr('شهري','Monthly','Mensuel'))),
              ],
              selected:{_period},
              onSelectionChanged:(v){setState(()=>_period=v.first);_load();},
            )),
            const SizedBox(width:8),
            OutlinedButton.icon(onPressed:_chooseDate,icon:const Icon(Icons.calendar_month),
              label:Text(_period=='monthly'?DateFormat('yyyy-MM').format(_date):DateFormat('yyyy-MM-dd').format(_date))),
          ]),
          const SizedBox(height:6),
          Align(alignment:AlignmentDirectional.centerStart,
            child:Text('\${tr('الفترة','Period','Période')}: \${DateFormat('yyyy-MM-dd').format(_from)} — \${DateFormat('yyyy-MM-dd').format(_until.subtract(const Duration(days:1)))}',
              style:Theme.of(context).textTheme.bodySmall)),
        ])),
        const Divider(height:1),
        Expanded(child:_loading ? const Center(child:CircularProgressIndicator())
          : _rows.isEmpty ? Center(child:Text(tr('لا توجد حركات معتمدة في هذه الفترة','No approved movements in this period','Aucun mouvement approuvé pendant cette période')))
          : ListView(padding:const EdgeInsets.all(12),children:[
            Card(child:ListTile(title:Text(_title),trailing:Text('\${_rows.length}',style:Theme.of(context).textTheme.titleLarge))),
            ..._rows.map((r){
              if(_report=='inventory'){
                return Card(child:ListTile(
                  leading:const Icon(Icons.inventory_2_outlined),
                  title:Text('\${r['product_name']}'),
                  subtitle:Text('\${tr('المستلم','Received','Reçu')}: \${numText(r['received_base'])} • \${tr('المنصرف','Issued','Sorties')}: \${numText(r['issued_base'])} • \${tr('المباع','Sold','Vendu')}: \${numText(r['sold_base'])}'),
                  trailing:Column(mainAxisAlignment:MainAxisAlignment.center,crossAxisAlignment:CrossAxisAlignment.end,
                    children:[Text(numText(r['balance_base']),style:const TextStyle(fontWeight:FontWeight.bold)),Text('\${r['unit_name']}',style:Theme.of(context).textTheme.labelSmall)]),
                ));
              }
              final icon=_report=='receipts'?Icons.move_to_inbox:(_report=='sales'?Icons.point_of_sale:Icons.outbox);
              return Card(child:ListTile(
                leading:Icon(icon),title:Text('\${r['product_name']}'),
                subtitle:Text('\${numText(r['quantity'])} \${r['unit_name']} • \${tr('بوحدة الأساس','Base units','Unité de base')}: \${numText(r['quantity_base'])} • \${tr('الفواتير','Documents','Documents')}: \${r['document_count']}'),
                trailing:Text(moneyText(r['total_minor'])),
              ));
            }),
          ])),
      ]),
    ),
  );
}
