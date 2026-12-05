import 'package:sqflite/sqflite.dart';
import 'wms_database.dart';

extension WmsOpeningStockOperations on WmsDatabase {
  Future<List<Map<String,Object?>>> openingStockSessions() async {
    final db=await database;
    return db.rawQuery('''
      SELECT s.*,
        (SELECT COUNT(*) FROM opening_stock_lines l WHERE l.session_id=s.id) line_count
      FROM opening_stock_sessions s ORDER BY s.id DESC
    ''');
  }

  Future<int> createOpeningStockSession({
    required String effectiveDate,
    required int createdBy,
    String? notes,
  }) async {
    final db=await database;
    return db.transaction((txn) async {
      final existing=await txn.rawQuery("SELECT COUNT(*) count FROM opening_stock_sessions WHERE status='approved'");
      if((existing.first['count'] as num).toInt()>0) {
        throw StateError('Opening inventory has already been approved. Use a physical stocktake for later corrections.');
      }
      final movementRows=await txn.rawQuery('SELECT COUNT(*) count FROM stock_movements');
      if((movementRows.first['count'] as num).toInt()>0) {
        throw StateError('Stock movements already exist. Do not add opening inventory on top of posted stock; use a physical stocktake.');
      }
      final date=DateTime.tryParse(effectiveDate);
      if(date==null || date.isAfter(DateTime.now())) throw ArgumentError('Opening date must be valid and cannot be in the future');
      final now=DateTime.now().toIso8601String();
      return txn.insert('opening_stock_sessions',{
        'session_no':'OPEN-${DateTime.now().microsecondsSinceEpoch}',
        'effective_date':effectiveDate,
        'status':'draft',
        'notes':notes,
        'created_by':createdBy,
        'created_at':now,
      });
    });
  }

  Future<List<Map<String,Object?>>> openingStockLines(int sessionId) async {
    final db=await database;
    return db.query('opening_stock_lines',where:'session_id=?',whereArgs:[sessionId],orderBy:'id');
  }

  Future<void> addOpeningStockLine({
    required int sessionId,
    required int productId,
    required String unitName,
    required double factorToBase,
    required double quantity,
    required int unitCostMinor,
    String? expiryDate,
  }) async {
    if(!quantity.isFinite || quantity<=0) throw ArgumentError('Quantity must be greater than zero');
    if(!factorToBase.isFinite || factorToBase<=0) throw ArgumentError('Unit conversion must be positive');
    if(unitCostMinor<0) throw ArgumentError('Cost cannot be negative');
    final db=await database;
    await db.transaction((txn) async {
      final sessions=await txn.query('opening_stock_sessions',where:'id=?',whereArgs:[sessionId],limit:1);
      if(sessions.isEmpty || sessions.first['status']!='draft') throw StateError('Only draft opening inventory can be edited');
      final products=await txn.query('products',where:'id=? AND is_active=1',whereArgs:[productId],limit:1);
      if(products.isEmpty) throw StateError('Product not found or inactive');
      final units=await txn.query('product_units',where:'product_id=? AND unit_name=? AND is_active=1',whereArgs:[productId,unitName],limit:1);
      if(units.isEmpty) throw StateError('Selected unit does not belong to this product');
      final configuredFactor=(units.first['factor_to_base'] as num).toDouble();
      if((configuredFactor-factorToBase).abs()>0.000001) throw StateError('Unit conversion changed; reload the product units');
      if(expiryDate!=null && DateTime.tryParse(expiryDate)==null) throw ArgumentError('Invalid expiry date');
      await txn.insert('opening_stock_lines',{
        'session_id':sessionId,'product_id':productId,
        'product_name_snapshot':products.first['name'],
        'unit_name_snapshot':unitName,
        'entered_quantity':quantity,
        'factor_to_base_snapshot':factorToBase,
        'base_quantity':quantity*factorToBase,
        'unit_cost_minor':unitCostMinor,
        'expiry_date':expiryDate,
        'created_at':DateTime.now().toIso8601String(),
      });
    });
  }

  Future<void> removeOpeningStockLine(int lineId) async {
    final db=await database;
    await db.transaction((txn) async {
      final rows=await txn.rawQuery('''
        SELECT l.id,s.status FROM opening_stock_lines l
        JOIN opening_stock_sessions s ON s.id=l.session_id WHERE l.id=?
      ''',[lineId]);
      if(rows.isEmpty || rows.first['status']!='draft') throw StateError('Only draft opening inventory lines can be removed');
      await txn.delete('opening_stock_lines',where:'id=?',whereArgs:[lineId]);
    });
  }

  Future<void> approveOpeningStockSession({
    required int sessionId,
    required int approvedBy,
  }) async {
    final db=await database;
    await db.transaction((txn) async {
      final sessions=await txn.query('opening_stock_sessions',where:'id=?',whereArgs:[sessionId],limit:1);
      if(sessions.isEmpty || sessions.first['status']!='draft') throw StateError('Only draft opening inventory can be approved');
      final already=await txn.rawQuery("SELECT COUNT(*) count FROM opening_stock_sessions WHERE status='approved'");
      final movements=await txn.rawQuery('SELECT COUNT(*) count FROM stock_movements');
      if((already.first['count'] as num).toInt()>0 || (movements.first['count'] as num).toInt()>0) {
        throw StateError('Opening inventory cannot be posted because stock movements already exist');
      }
      final lines=await txn.query('opening_stock_lines',where:'session_id=?',whereArgs:[sessionId],orderBy:'id');
      if(lines.isEmpty) throw StateError('Add at least one opening stock line before approval');
      final session=sessions.first;
      final effectiveDate=session['effective_date'] as String;
      final postedAt=DateTime.parse('${effectiveDate}T00:00:00').toIso8601String();
      final now=DateTime.now().toIso8601String();
      final documentId=await txn.insert('documents',{
        'document_no':'OPEN-STOCK-${DateTime.now().microsecondsSinceEpoch}',
        'kind':'receipt','document_type':'opening_stock','status':'approved',
        'party_type':'warehouse','party_name_snapshot':'Opening inventory',
        'notes':session['notes'] ?? 'Opening inventory',
        'created_by':session['created_by'],'created_at':postedAt,
        'submitted_at':postedAt,'approved_by':approvedBy,'approved_at':postedAt,
      });
      for(final line in lines) {
        final lineId=await txn.insert('document_lines',{
          'document_id':documentId,'product_id':line['product_id'],
          'product_name_snapshot':line['product_name_snapshot'],
          'unit_name_snapshot':line['unit_name_snapshot'],
          'entered_quantity':line['entered_quantity'],
          'factor_to_base_snapshot':line['factor_to_base_snapshot'],
          'base_quantity':line['base_quantity'],
          'unit_price_minor':line['unit_cost_minor'],
          'packaging_note':'Opening inventory cost per entered unit',
          'created_at':postedAt,
        });
        final movementId=await txn.insert('stock_movements',{
          'document_id':documentId,'document_line_id':lineId,
          'product_id':line['product_id'],'direction':'IN',
          'quantity_base':line['base_quantity'],
          'created_by':approvedBy,'created_at':postedAt,
        });
        final batchId=await txn.insert('stock_batches',{
          'product_id':line['product_id'],'receipt_document_id':documentId,
          'receipt_document_line_id':lineId,'expiry_date':line['expiry_date'],
          'received_quantity_base':line['base_quantity'],
          'received_quantity':line['entered_quantity'],
          'unit_name_snapshot':line['unit_name_snapshot'],
          'factor_to_base_snapshot':line['factor_to_base_snapshot'],
          'created_at':postedAt,
        });
        await txn.insert('stock_movement_allocations',{
          'stock_movement_id':movementId,'batch_id':batchId,
          'quantity_base':line['base_quantity'],
          'entered_quantity':line['entered_quantity'],
          'unit_name_snapshot':line['unit_name_snapshot'],
          'factor_to_base_snapshot':line['factor_to_base_snapshot'],
        });
      }
      await txn.insert('approval_history',{
        'document_id':documentId,'action':'approved','actor_id':approvedBy,
        'actor_name_snapshot':'User #$approvedBy',
        'notes':'Opening inventory approved',
        'created_at':now,
      });
      await txn.insert('audit_log',{
        'entity_type':'opening_stock_session','entity_id':sessionId,
        'action':'approved','actor_id':approvedBy,
        'details':'Opening inventory document #$documentId',
        'created_at':now,
      });
      await txn.update('opening_stock_sessions',{
        'status':'approved','document_id':documentId,
        'approved_by':approvedBy,'approved_at':now,
      },where:'id=?',whereArgs:[sessionId]);
    });
  }
}
