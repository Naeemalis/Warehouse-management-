import 'package:sqflite/sqflite.dart';
import 'wms_database.dart';

Future<void> createManufacturingSchema(DatabaseExecutor db) async {
  await db.execute('''CREATE TABLE IF NOT EXISTS manufacturing_boms (
    id INTEGER PRIMARY KEY AUTOINCREMENT, output_product_id INTEGER NOT NULL REFERENCES products(id),
    version INTEGER NOT NULL, standard_output_quantity REAL NOT NULL CHECK(standard_output_quantity>0),
    is_active INTEGER NOT NULL DEFAULT 1, notes TEXT, created_by INTEGER, created_at TEXT NOT NULL,
    UNIQUE(output_product_id,version))''');
  await db.execute('''CREATE TABLE IF NOT EXISTS manufacturing_bom_lines (
    id INTEGER PRIMARY KEY AUTOINCREMENT, bom_id INTEGER NOT NULL REFERENCES manufacturing_boms(id) ON DELETE CASCADE,
    component_product_id INTEGER NOT NULL REFERENCES products(id), quantity_base REAL NOT NULL CHECK(quantity_base>0), notes TEXT)''');
  await db.execute('''CREATE TABLE IF NOT EXISTS manufacturing_orders (
    id INTEGER PRIMARY KEY AUTOINCREMENT, order_no TEXT NOT NULL UNIQUE,
    bom_id INTEGER NOT NULL REFERENCES manufacturing_boms(id), output_product_id INTEGER NOT NULL REFERENCES products(id),
    planned_quantity REAL NOT NULL, actual_good_quantity REAL NOT NULL DEFAULT 0,
    factory_location_id INTEGER NOT NULL REFERENCES stock_locations(id),
    issue_document_id INTEGER REFERENCES documents(id), return_document_id INTEGER REFERENCES documents(id),
    output_document_id INTEGER REFERENCES documents(id),
    status TEXT NOT NULL DEFAULT 'awaiting_material_approval',
    direct_labor_cost_minor INTEGER NOT NULL DEFAULT 0, energy_cost_minor INTEGER NOT NULL DEFAULT 0,
    overhead_cost_minor INTEGER NOT NULL DEFAULT 0, total_material_cost_minor INTEGER NOT NULL DEFAULT 0,
    total_production_cost_minor INTEGER NOT NULL DEFAULT 0, created_by INTEGER, created_at TEXT NOT NULL, completed_at TEXT)''');
  await db.execute('''CREATE TABLE IF NOT EXISTS manufacturing_order_materials (
    id INTEGER PRIMARY KEY AUTOINCREMENT, order_id INTEGER NOT NULL REFERENCES manufacturing_orders(id) ON DELETE CASCADE,
    component_product_id INTEGER NOT NULL REFERENCES products(id), issue_document_line_id INTEGER NOT NULL REFERENCES document_lines(id),
    planned_quantity_base REAL NOT NULL, issued_quantity_base REAL NOT NULL,
    actual_consumed_quantity_base REAL NOT NULL DEFAULT 0, returned_quantity_base REAL NOT NULL DEFAULT 0,
    actual_cost_minor INTEGER NOT NULL DEFAULT 0)''');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_manufacturing_bom_output ON manufacturing_boms(output_product_id,is_active)');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_manufacturing_order_status ON manufacturing_orders(status,created_at)');
  await db.execute('''CREATE TABLE IF NOT EXISTS manufacturing_order_workers (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    order_id INTEGER NOT NULL REFERENCES manufacturing_orders(id) ON DELETE CASCADE,
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
    work_role TEXT NOT NULL CHECK(work_role IN ('responsible','assistant')),
    hours_worked REAL NOT NULL DEFAULT 0 CHECK(hours_worked>=0),
    labor_cost_minor INTEGER NOT NULL DEFAULT 0 CHECK(labor_cost_minor>=0),
    created_at TEXT NOT NULL,
    UNIQUE(order_id,user_id)
  )''');
  await db.execute('''CREATE TABLE IF NOT EXISTS manufacturing_order_costs (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    order_id INTEGER NOT NULL REFERENCES manufacturing_orders(id) ON DELETE CASCADE,
    cost_category TEXT NOT NULL CHECK(cost_category IN ('energy','water','fuel','packaging','maintenance','rent','license','tax','transport','other')),
    description TEXT NOT NULL,
    amount_minor INTEGER NOT NULL CHECK(amount_minor>=0),
    allocation_basis TEXT NOT NULL DEFAULT 'direct',
    created_by INTEGER,
    created_at TEXT NOT NULL
  )''');
  await db.execute('''CREATE TABLE IF NOT EXISTS manufacturing_order_losses (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    order_id INTEGER NOT NULL REFERENCES manufacturing_orders(id) ON DELETE CASCADE,
    loss_type TEXT NOT NULL CHECK(loss_type IN ('normal_process','abnormal','damaged_input','rejected_output','by_product')),
    product_id INTEGER REFERENCES products(id),
    quantity_base REAL NOT NULL CHECK(quantity_base>0),
    reason TEXT NOT NULL,
    created_by INTEGER,
    created_at TEXT NOT NULL
  )''');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_mfg_workers_order ON manufacturing_order_workers(order_id)');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_mfg_costs_order ON manufacturing_order_costs(order_id)');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_mfg_losses_order ON manufacturing_order_losses(order_id)');
}

extension WmsManufacturingOperations on WmsDatabase {
  Future<int> createManufacturingProduct({required String name, required String baseUnitName, String? code, String trackingMode='count', int salePriceMinor=0}) async {
    final n=name.trim(),u=baseUnitName.trim();
    if(n.isEmpty||u.isEmpty||!['count','weight','volume'].contains(trackingMode)) throw ArgumentError('Valid product name, base unit and tracking mode are required');
    final db=await database;
    return db.transaction((txn) async {
      final old=await txn.query('products',where:'name=? COLLATE NOCASE AND is_active=1',whereArgs:[n],limit:1);
      if(old.isNotEmpty) throw StateError('Product already exists; select its existing record');
      final now=DateTime.now().toIso8601String();
      final id=await txn.insert('products',{'code':code?.trim().isEmpty==true?null:code?.trim(),'name':n,'base_unit_name':u,'tracking_mode':trackingMode,'purchase_price_minor':0,'issue_price_minor':salePriceMinor,'min_stock_base':0,'is_active':1,'approval_status':'approved','approved_at':now,'created_at':now,'updated_at':now});
      await txn.insert('product_units',{'product_id':id,'unit_name':u,'factor_to_base':1,'sort_order':0,'sale_price_minor':salePriceMinor,'is_purchase_unit':1,'is_active':1,'created_at':now});
      await txn.insert('audit_log',{'entity_type':'product','entity_id':id,'action':'created_for_manufacturing','details':'Finished product created for manufacturing','created_at':now});
      return id;
    });
  }

  Future<int> saveManufacturingBom({required int outputProductId,required double standardOutputQuantity,required List<Map<String,Object?>> components,required int createdBy,String? notes}) async {
    if(!standardOutputQuantity.isFinite||standardOutputQuantity<=0||components.isEmpty) throw ArgumentError('Output quantity and components are required');
    final db=await database;
    return db.transaction((txn) async {
      final p=await txn.query('products',where:"id=? AND is_active=1 AND approval_status='approved'",whereArgs:[outputProductId],limit:1);
      if(p.isEmpty) throw StateError('Finished product not found');
      final v=await txn.rawQuery('SELECT COALESCE(MAX(version),0)+1 AS v FROM manufacturing_boms WHERE output_product_id=?',[outputProductId]);
      final now=DateTime.now().toIso8601String();
      final id=await txn.insert('manufacturing_boms',{'output_product_id':outputProductId,'version':v.first['v'],'standard_output_quantity':standardOutputQuantity,'is_active':1,'notes':notes,'created_by':createdBy,'created_at':now});
      final seen=<int>{};
      for(final c in components){
        final pid=c['product_id'] as int,qty=(c['quantity_base'] as num).toDouble();
        if(pid==outputProductId||qty<=0||!qty.isFinite||!seen.add(pid)) throw ArgumentError('Invalid or duplicate recipe component');
        final cp=await txn.query('products',where:"id=? AND is_active=1 AND approval_status='approved'",whereArgs:[pid],limit:1);
        if(cp.isEmpty) throw StateError('Recipe component not found');
        await txn.insert('manufacturing_bom_lines',{'bom_id':id,'component_product_id':pid,'quantity_base':qty,'notes':c['notes']});
      }
      await txn.update('manufacturing_boms',{'is_active':0},where:'output_product_id=? AND id<>?',whereArgs:[outputProductId,id]);
      return id;
    });
  }

  Future<List<Map<String,Object?>>> listManufacturingBoms() async {
    final db=await database;
    return db.rawQuery("SELECT b.*,p.name AS output_product_name,p.base_unit_name FROM manufacturing_boms b JOIN products p ON p.id=b.output_product_id WHERE b.is_active=1 ORDER BY p.name COLLATE NOCASE");
  }

  Future<List<Map<String,Object?>>> listManufacturingBomLines(int bomId) async {
    final db=await database;
    return db.rawQuery("SELECT bl.*,p.name AS component_product_name,p.base_unit_name FROM manufacturing_bom_lines bl JOIN products p ON p.id=bl.component_product_id WHERE bl.bom_id=? ORDER BY p.name COLLATE NOCASE",[bomId]);
  }

  Future<List<Map<String,Object?>>> listManufacturingOrders() async {
    final db=await database;
    return db.rawQuery("SELECT o.*,p.name AS output_product_name,d.document_no AS issue_document_no FROM manufacturing_orders o JOIN products p ON p.id=o.output_product_id LEFT JOIN documents d ON d.id=o.issue_document_id ORDER BY o.created_at DESC,o.id DESC");
  }

  Future<int> createManufacturingOrder({required int bomId,required double plannedQuantity,required int factoryLocationId,required int createdBy}) async {
    if(!plannedQuantity.isFinite||plannedQuantity<=0) throw ArgumentError('Production quantity must be positive');
    final db=await database;
    final r=await db.transaction((txn) async {
      final bs=await txn.query('manufacturing_boms',where:'id=? AND is_active=1',whereArgs:[bomId],limit:1);
      if(bs.isEmpty) throw StateError('Active recipe not found');
      final bom=bs.first;
      final loc=await txn.query('stock_locations',where:"id=? AND location_type='factory' AND is_active=1",whereArgs:[factoryLocationId],limit:1);
      if(loc.isEmpty) throw StateError('Select the factory warehouse');
      final comps=await txn.query('manufacturing_bom_lines',where:'bom_id=?',whereArgs:[bomId]);
      if(comps.isEmpty) throw StateError('Recipe has no materials');
      final now=DateTime.now().toIso8601String(),stamp=DateTime.now().microsecondsSinceEpoch,orderNo='MFG-$stamp';
      final order=await txn.insert('manufacturing_orders',{'order_no':orderNo,'bom_id':bomId,'output_product_id':bom['output_product_id'],'planned_quantity':plannedQuantity,'factory_location_id':factoryLocationId,'status':'awaiting_material_approval','created_by':createdBy,'created_at':now});
      final issue=await txn.insert('documents',{'document_no':'MFG-ISS-$stamp','kind':'issue','document_type':'production_issue','status':'draft','party_type':'department','party_name_snapshot':'Internal production '+orderNo,'stock_location_id':factoryLocationId,'notes':'Raw materials for '+orderNo,'created_by':createdBy,'created_at':now});
      final standard=(bom['standard_output_quantity'] as num).toDouble();
      for(final c in comps){
        final pid=c['component_product_id'] as int,required=(c['quantity_base'] as num).toDouble()*plannedQuantity/standard;
        final stockRows=await txn.rawQuery("""
          SELECT COALESCE((SELECT SUM(CASE WHEN direction='IN' THEN quantity_base ELSE -quantity_base END)
            FROM stock_movements WHERE product_id=?),0)
          - COALESCE((SELECT SUM(CASE WHEN action='flag' THEN quantity_base
            WHEN action IN ('write_off','restore') THEN -quantity_base ELSE 0 END)
            FROM hr_inventory_condition_events WHERE product_id=? AND condition_type='damaged'),0) AS balance
        """,[pid,pid]);
        final available=(stockRows.first['balance'] as num).toDouble();
        if(required>available+0.000001) {
          final material=await txn.query('products',columns:['name'],where:'id=?',whereArgs:[pid],limit:1);
          throw StateError('Raw material shortage: '+(material.first['name']??pid.toString()).toString()+
            '. Required: '+required.toString()+'; available: '+available.toString()+
            '. Receive the missing quantity from an external supplier, then create the order again.');
        }
        final p=await txn.query('products',where:'id=?',whereArgs:[pid],limit:1);
        final u=await txn.query('product_units',where:'product_id=? AND is_active=1',whereArgs:[pid],orderBy:'sort_order,id',limit:1);
        if(p.isEmpty||u.isEmpty) throw StateError('Material or base unit missing');
        final line=await txn.insert('document_lines',{'document_id':issue,'product_id':pid,'product_name_snapshot':p.first['name'],'unit_name_snapshot':p.first['base_unit_name'],'entered_quantity':required,'factor_to_base_snapshot':1,'base_quantity':required,'unit_price_minor':0,'packaging_note':'Production order '+orderNo,'created_at':now});
        await txn.insert('manufacturing_order_materials',{'order_id':order,'component_product_id':pid,'issue_document_line_id':line,'planned_quantity_base':required,'issued_quantity_base':required});
      }
      await txn.update('manufacturing_orders',{'issue_document_id':issue},where:'id=?',whereArgs:[order]);
      return {'order':order,'issue':issue};
    });
    await submitDocument(documentId:r['issue'] as int,userId:createdBy);
    return r['order'] as int;
  }

  Future<List<Map<String,Object?>>> listManufacturingOrderMaterials(int orderId) async {
    final db=await database;
    return db.rawQuery("SELECT m.*,p.name AS product_name,p.base_unit_name FROM manufacturing_order_materials m JOIN products p ON p.id=m.component_product_id WHERE m.order_id=? ORDER BY m.id",[orderId]);
  }

  Future<void> completeManufacturingOrder({required int orderId,required double goodOutputQuantity,required Map<int,double> actualConsumptionBase,required int directLaborCostMinor,required int energyCostMinor,required int overheadCostMinor,required int userId,String? outputExpiryDate}) async {
    if(!goodOutputQuantity.isFinite||goodOutputQuantity<=0||directLaborCostMinor<0||energyCostMinor<0||overheadCostMinor<0) throw ArgumentError('Invalid output quantity or production costs');
    final db=await database;
    final os=await db.query('manufacturing_orders',where:'id=?',whereArgs:[orderId],limit:1);
    if(os.isEmpty||os.first['status']!='materials_issued') throw StateError('Material issue must be approved first');
    final o=os.first,issueId=o['issue_document_id'] as int;
    final mats=await db.rawQuery("SELECT m.*,l.product_name_snapshot,l.unit_name_snapshot,l.factor_to_base_snapshot FROM manufacturing_order_materials m JOIN document_lines l ON l.id=m.issue_document_line_id WHERE m.order_id=? ORDER BY m.id",[orderId]);
    final returns=<Map<String,Object?>>[];
    var materialCost=0;
    for(final m in mats){
      final pid=m['component_product_id'] as int,issued=(m['issued_quantity_base'] as num).toDouble(),used=actualConsumptionBase[pid]??issued;
      if(!used.isFinite||used<0||used>issued+0.000001) throw StateError('Actual consumption exceeds issued quantity for '+m['product_name_snapshot'].toString());
      final unused=issued-used,lineId=m['issue_document_line_id'] as int;
      final movements=await db.query('stock_movements',where:'document_line_id=? AND direction=?',whereArgs:[lineId,'OUT'],limit:1);
      if(movements.isEmpty) throw StateError('Material issue allocation missing');
      final alloc=await db.query('stock_movement_allocations',where:'stock_movement_id=?',whereArgs:[movements.first['id']],orderBy:'id');
      var remaining=used,cost=0.0;
      for(final a in alloc){
        if(remaining<=0.000001) break;
        final q=(a['quantity_base'] as num).toDouble(),take=q<remaining?q:remaining;
        final cr=await db.rawQuery("SELECT CAST(l.unit_price_minor AS REAL)/l.factor_to_base_snapshot AS cost FROM stock_batches b JOIN document_lines l ON l.id=b.receipt_document_line_id WHERE b.id=?",[a['batch_id']]);
        cost+=take*(cr.isEmpty?0.0:(cr.first['cost'] as num).toDouble());remaining-=take;
      }
      if(remaining>0.000001) throw StateError('Unable to value consumed materials');
      materialCost+=cost.round();
      await db.update('manufacturing_order_materials',{'actual_consumed_quantity_base':used,'returned_quantity_base':unused,'actual_cost_minor':cost.round()},where:'id=?',whereArgs:[m['id']]);
      if(unused>0.000001) returns.add({'product_id':pid,'product_name':m['product_name_snapshot'],'unit_name':m['unit_name_snapshot'],'quantity':unused,'factor':m['factor_to_base_snapshot'],'source_line':lineId});
    }
    final now=DateTime.now().toIso8601String();
    int? returnId;
    if(returns.isNotEmpty){
      final stamp=DateTime.now().microsecondsSinceEpoch;
      returnId=await db.insert('documents',{'document_no':'MFG-RET-$stamp','kind':'return_in','document_type':'production_return','status':'draft','party_type':'department','party_name_snapshot':'Production return '+o['order_no'].toString(),'reference_document_id':issueId,'stock_location_id':o['factory_location_id'],'created_by':userId,'created_at':now,'notes':'Unused materials returned'});
      for(final x in returns){
        await db.insert('document_lines',{'document_id':returnId,'product_id':x['product_id'],'product_name_snapshot':x['product_name'],'unit_name_snapshot':x['unit_name'],'entered_quantity':x['quantity'],'factor_to_base_snapshot':x['factor'],'base_quantity':x['quantity'],'unit_price_minor':0,'packaging_note':'Unused production material','created_at':now,'reference_document_line_id':x['source_line']});
      }
      await submitDocument(documentId:returnId,userId:userId);
      await approveDocument(documentId:returnId,approverId:userId);
    }
    final extraCosts=await db.rawQuery('SELECT COALESCE(SUM(amount_minor),0) AS total FROM manufacturing_order_costs WHERE order_id=?',[orderId]);
    final additionalCost=(extraCosts.first['total'] as num).round();
    final total=materialCost+directLaborCostMinor+energyCostMinor+overheadCostMinor+additionalCost;
    final ps=await db.query('products',where:'id=?',whereArgs:[o['output_product_id']],limit:1);
    final us=await db.query('product_units',where:'product_id=? AND is_active=1',whereArgs:[o['output_product_id']],orderBy:'sort_order,id',limit:1);
    if(ps.isEmpty||us.isEmpty) throw StateError('Finished product or base unit missing');
    final stamp=DateTime.now().microsecondsSinceEpoch;
    final output=await db.insert('documents',{'document_no':'MFG-OUT-$stamp','kind':'receipt','document_type':'manufacturing_output','status':'draft','party_type':'department','party_name_snapshot':'Internal factory production','stock_location_id':o['factory_location_id'],'reference_document_id':issueId,'notes':'Finished output from '+o['order_no'].toString(),'created_by':userId,'created_at':now});
    final u=us.first;
    final line=await db.insert('document_lines',{'document_id':output,'product_id':o['output_product_id'],'product_name_snapshot':ps.first['name'],'unit_name_snapshot':u['unit_name'],'entered_quantity':goodOutputQuantity,'factor_to_base_snapshot':1,'base_quantity':goodOutputQuantity,'unit_price_minor':(total/goodOutputQuantity).round(),'packaging_note':'Manufacturing order '+o['order_no'].toString(),'created_at':now});
    if(outputExpiryDate!=null){
      if(DateTime.tryParse(outputExpiryDate)==null) throw ArgumentError('Invalid expiry date');
      await db.insert('document_line_expiry_splits',{'document_line_id':line,'expiry_date':outputExpiryDate,'entered_quantity':goodOutputQuantity,'unit_name_snapshot':u['unit_name'],'factor_to_base_snapshot':1,'quantity_base':goodOutputQuantity,'created_at':now});
    }
    await db.update('manufacturing_orders',{'return_document_id':returnId,'output_document_id':output,'actual_good_quantity':goodOutputQuantity,'direct_labor_cost_minor':directLaborCostMinor,'energy_cost_minor':energyCostMinor,'overhead_cost_minor':overheadCostMinor,'total_material_cost_minor':materialCost,'total_production_cost_minor':total,'status':'awaiting_output_approval'},where:'id=?',whereArgs:[orderId]);
    await submitDocument(documentId:output,userId:userId);
    await approveDocument(documentId:output,approverId:userId);
    final planned=(o['planned_quantity'] as num).toDouble();
    final rejected=(planned-goodOutputQuantity);
    if(rejected>0.000001){
      await db.insert('manufacturing_order_losses',{
        'order_id':orderId,
        'loss_type':'rejected_output',
        'product_id':o['output_product_id'],
        'quantity_base':rejected,
        'reason':'Automatically calculated: planned output minus good output',
        'created_by':userId,
        'created_at':DateTime.now().toIso8601String(),
      });
    }
    await db.update('manufacturing_orders',{'status':'completed','completed_at':DateTime.now().toIso8601String()},where:'id=?',whereArgs:[orderId]);

  }

  Future<List<Map<String,Object?>>> listManufacturingEmployees() async {
    final db=await database;
    return db.query('users',columns:['id','full_name','username'],where:'is_active=1',orderBy:'full_name COLLATE NOCASE');
  }

  Future<void> saveManufacturingTeam({required int orderId,required int responsibleUserId,required List<int> assistantUserIds,required int userId}) async {
    final db=await database;
    final ids=<int>{responsibleUserId,...assistantUserIds};
    if(ids.length!=assistantUserIds.length+1) throw ArgumentError('The responsible employee cannot be repeated as an assistant');
    await db.transaction((txn) async {
      final order=await txn.query('manufacturing_orders',columns:['status'],where:'id=?',whereArgs:[orderId],limit:1);
      if(order.isEmpty||order.first['status']=='completed') throw StateError('Open production order not found');
      final employees=await txn.query('users',columns:['id'],where:'is_active=1 AND id IN (${List.filled(ids.length,'?').join(',')})',whereArgs:ids.toList());
      if(employees.length!=ids.length) throw StateError('One or more selected employees are inactive or missing');
      await txn.delete('manufacturing_order_workers',where:'order_id=?',whereArgs:[orderId]);
      final now=DateTime.now().toIso8601String();
      await txn.insert('manufacturing_order_workers',{'order_id':orderId,'user_id':responsibleUserId,'work_role':'responsible','created_at':now});
      for(final id in assistantUserIds){
        await txn.insert('manufacturing_order_workers',{'order_id':orderId,'user_id':id,'work_role':'assistant','created_at':now});
      }
      await txn.insert('audit_log',{'entity_type':'manufacturing_order','entity_id':orderId,'action':'team_assigned','actor_id':userId,'details':'Production responsible and assistants assigned','created_at':now});
    });
  }

  Future<List<Map<String,Object?>>> listManufacturingTeam(int orderId) async {
    final db=await database;
    return db.rawQuery("SELECT w.*,u.full_name FROM manufacturing_order_workers w JOIN users u ON u.id=w.user_id WHERE w.order_id=? ORDER BY CASE w.work_role WHEN 'responsible' THEN 0 ELSE 1 END,u.full_name",[orderId]);
  }

  Future<void> addManufacturingCost({required int orderId,required String category,required String description,required int amountMinor,required int userId,String allocationBasis='direct'}) async {
    const categories={'energy','water','fuel','packaging','maintenance','rent','license','tax','transport','other'};
    if(!categories.contains(category)||description.trim().isEmpty||amountMinor<0||!{'direct','machine_hours','labor_hours','area','production_quantity'}.contains(allocationBasis)) throw ArgumentError('Invalid production cost');
    final db=await database;
    await db.transaction((txn) async {
      final rows=await txn.query('manufacturing_orders',columns:['status'],where:'id=?',whereArgs:[orderId],limit:1);
      if(rows.isEmpty||rows.first['status']=='completed') throw StateError('Cannot change costs on a completed production order');
      await txn.insert('manufacturing_order_costs',{'order_id':orderId,'cost_category':category,'description':description.trim(),'amount_minor':amountMinor,'allocation_basis':allocationBasis,'created_by':userId,'created_at':DateTime.now().toIso8601String()});
      await txn.insert('audit_log',{'entity_type':'manufacturing_order','entity_id':orderId,'action':'cost_added','actor_id':userId,'details':'Additional production cost recorded: '+category,'created_at':DateTime.now().toIso8601String()});
    });
  }

  Future<void> recordManufacturingLoss({required int orderId,required String lossType,int? productId,required double quantityBase,required String reason,required int userId}) async {
    if(!{'normal_process','abnormal','damaged_input','rejected_output','by_product'}.contains(lossType)||!quantityBase.isFinite||quantityBase<=0||reason.trim().isEmpty) throw ArgumentError('Invalid loss or by-product record');
    final db=await database;
    await db.transaction((txn) async {
      final rows=await txn.query('manufacturing_orders',columns:['status'],where:'id=?',whereArgs:[orderId],limit:1);
      if(rows.isEmpty||rows.first['status']=='completed') throw StateError('Cannot add loss to a completed order');
      await txn.insert('manufacturing_order_losses',{'order_id':orderId,'loss_type':lossType,'product_id':productId,'quantity_base':quantityBase,'reason':reason.trim(),'created_by':userId,'created_at':DateTime.now().toIso8601String()});
    });
  }

  Future<List<Map<String,Object?>>> manufacturingProductProfitability() async {
    final db=await database;
    return db.rawQuery("""
      SELECT p.id AS product_id,p.name AS product_name,p.issue_price_minor AS current_sale_price_minor,
        COUNT(DISTINCT o.id) AS production_batches,
        COALESCE(SUM(o.actual_good_quantity),0) AS produced_quantity,
        COALESCE((SELECT SUM(x.quantity_base) FROM manufacturing_order_losses x
          JOIN manufacturing_orders mo ON mo.id=x.order_id
          WHERE mo.output_product_id=p.id AND mo.status='completed'
            AND x.loss_type='rejected_output'),0) AS wasted_quantity,
        COALESCE(SUM(o.total_production_cost_minor),0) AS production_cost_minor,
        CASE WHEN SUM(o.actual_good_quantity)>0 THEN
          CAST(SUM(o.total_production_cost_minor) AS REAL)/SUM(o.actual_good_quantity) ELSE 0 END AS average_unit_cost_minor,
        COALESCE((SELECT SUM(l.entered_quantity) FROM document_lines l
          JOIN documents d ON d.id=l.document_id
          WHERE l.product_id=p.id AND d.kind='issue' AND d.status='approved'
            AND d.document_type='sale'),0) AS sold_quantity,
        COALESCE((SELECT SUM(l.entered_quantity*l.unit_price_minor) FROM document_lines l
          JOIN documents d ON d.id=l.document_id
          WHERE l.product_id=p.id AND d.kind='issue' AND d.status='approved'
            AND d.document_type='sale'),0) AS sales_revenue_minor,
        COALESCE((SELECT SUM(l.entered_quantity) FROM document_lines l
          JOIN documents d ON d.id=l.document_id
          WHERE l.product_id=p.id AND d.kind='issue' AND d.status='approved'
            AND d.document_type='sale'),0) *
          CASE WHEN SUM(o.actual_good_quantity)>0 THEN CAST(SUM(o.total_production_cost_minor) AS REAL)/SUM(o.actual_good_quantity) ELSE 0 END AS estimated_sold_cost_minor,
        COALESCE((SELECT SUM(l.entered_quantity*l.unit_price_minor) FROM document_lines l
          JOIN documents d ON d.id=l.document_id
          WHERE l.product_id=p.id AND d.kind='issue' AND d.status='approved'
            AND d.document_type='sale'),0) -
        (COALESCE((SELECT SUM(l.entered_quantity) FROM document_lines l
          JOIN documents d ON d.id=l.document_id
          WHERE l.product_id=p.id AND d.kind='issue' AND d.status='approved'
            AND d.document_type='sale'),0) *
          CASE WHEN SUM(o.actual_good_quantity)>0 THEN CAST(SUM(o.total_production_cost_minor) AS REAL)/SUM(o.actual_good_quantity) ELSE 0 END) AS estimated_gross_profit_minor
      FROM products p
      JOIN manufacturing_orders o ON o.output_product_id=p.id AND o.status='completed'
      GROUP BY p.id,p.name,p.issue_price_minor
      ORDER BY p.name COLLATE NOCASE
    """);
  }
}
