import 'package:sqflite/sqflite.dart';
import 'wms_database.dart';

extension WmsStocktakeOperations on WmsDatabase {
  Future<int> createStocktakeSession({required int createdBy,String? notes}) async {
    final db=await database;
    return db.transaction((txn) async {
      final now=DateTime.now().toIso8601String();
      final sessionId=await txn.insert('stocktake_sessions',{
        'session_no':'STK-${DateTime.now().microsecondsSinceEpoch}',
        'status':'draft','started_at':now,'notes':notes,
        'created_by':createdBy,
      });
      final products=await txn.query('products',where:'is_active=1',orderBy:'name COLLATE NOCASE');
      for(final product in products){
        final balance=await txn.rawQuery("""
          SELECT COALESCE(SUM(CASE WHEN direction='IN' THEN quantity_base ELSE -quantity_base END),0) quantity
          FROM stock_movements WHERE product_id=?
        """,[product['id']]);
        await txn.insert('stocktake_lines',{
          'session_id':sessionId,'product_id':product['id'],
          'expected_quantity_base':(balance.first['quantity'] as num).toDouble(),
        });
      }
      return sessionId;
    });
  }

  Future<List<Map<String,Object?>>> stocktakeSessions() async {
    final db=await database;
    return db.rawQuery("""
      SELECT s.*,(SELECT COUNT(*) FROM stocktake_lines l WHERE l.session_id=s.id) line_count,
        (SELECT COUNT(*) FROM stocktake_lines l WHERE l.session_id=s.id AND l.counted_quantity_base IS NOT NULL) counted_count
      FROM stocktake_sessions s ORDER BY s.id DESC
    """);
  }

  Future<List<Map<String,Object?>>> stocktakeLines(int sessionId) async {
    final db=await database;
    return db.rawQuery("""
      SELECT l.*,p.name,p.base_unit_name FROM stocktake_lines l
      JOIN products p ON p.id=l.product_id
      WHERE l.session_id=? ORDER BY p.name COLLATE NOCASE
    """,[sessionId]);
  }

  Future<void> recordStocktakeCount({
    required int lineId,
    required double countedQuantityBase,
    required int countedBy,
    String? notes,
  }) async {
    if(countedQuantityBase<0) throw ArgumentError('Counted quantity cannot be negative');
    final db=await database;
    await db.transaction((txn) async {
      final lines=await txn.rawQuery("""
        SELECT l.id,s.status FROM stocktake_lines l
        JOIN stocktake_sessions s ON s.id=l.session_id WHERE l.id=?
      """,[lineId]);
      if(lines.isEmpty || lines.first['status']!='draft') throw StateError('Only draft stocktake lines can be edited');
      final line=await txn.query('stocktake_lines',where:'id=?',whereArgs:[lineId],limit:1);
      final expected=(line.first['expected_quantity_base'] as num).toDouble();
      await txn.update('stocktake_lines',{
        'counted_quantity_base':countedQuantityBase,
        'variance_quantity_base':countedQuantityBase-expected,
        'counted_by':countedBy,'counted_at':DateTime.now().toIso8601String(),
        'notes':notes,
      },where:'id=?',whereArgs:[lineId]);
    });
  }

  Future<void> approveStocktakeSession({required int sessionId,required int approvedBy}) async {
    final db=await database;
    await db.transaction((txn) async {
      final sessions=await txn.query('stocktake_sessions',where:'id=?',whereArgs:[sessionId],limit:1);
      if(sessions.isEmpty || sessions.first['status']!='draft') throw StateError('Only draft stocktake sessions can be approved');
      final lines=await txn.query('stocktake_lines',where:'session_id=?',whereArgs:[sessionId],orderBy:'product_id');
      if(lines.isEmpty || lines.any((l)=>l['counted_quantity_base']==null)) throw StateError('Every stocktake item must be counted before approval');
      final differences=lines.where((l)=>((l['variance_quantity_base'] as num).toDouble()).abs()>0.000001).toList();
      final now=DateTime.now().toIso8601String();
      int? documentId;
      if(differences.isNotEmpty){
        documentId=await txn.insert('documents',{
          'document_no':'STK-ADJ-$sessionId-${DateTime.now().microsecondsSinceEpoch}',
          'kind':'adjustment','document_type':'standard','status':'approved',
          'party_type':'warehouse','party_name_snapshot':'Physical stocktake adjustment',
          'notes':'Stocktake session #$sessionId','created_by':approvedBy,
          'created_at':now,'submitted_at':now,'approved_by':approvedBy,'approved_at':now,
        });
      }
      for(final line in differences){
        final productRows=await txn.query('products',where:'id=?',whereArgs:[line['product_id']],limit:1);
        if(productRows.isEmpty) throw StateError('Stocktake product no longer exists');
        final product=productRows.first;
        final variance=(line['variance_quantity_base'] as num).toDouble();
        final quantity=variance.abs();
        final baseUnit=product['base_unit_name'] as String;
        final lineId=await txn.insert('document_lines',{
          'document_id':documentId,'product_id':line['product_id'],
          'product_name_snapshot':product['name'],'unit_name_snapshot':baseUnit,
          'entered_quantity':quantity,'factor_to_base_snapshot':1.0,
          'base_quantity':quantity,'unit_price_minor':0,
          'packaging_note':'Physical stocktake variance','created_at':now,
        });
        final movementId=await txn.insert('stock_movements',{
          'document_id':documentId,'document_line_id':lineId,
          'product_id':line['product_id'],'direction':variance>0?'IN':'OUT',
          'quantity_base':quantity,'created_by':approvedBy,'created_at':now,
        });
        if(variance>0){
          final batchId=await txn.insert('stock_batches',{
            'product_id':line['product_id'],'receipt_document_id':documentId,
            'receipt_document_line_id':lineId,'expiry_date':null,
            'received_quantity_base':quantity,'received_quantity':quantity,
            'unit_name_snapshot':baseUnit,'factor_to_base_snapshot':1.0,
            'created_at':now,
          });
          await txn.insert('stock_movement_allocations',{
            'stock_movement_id':movementId,'batch_id':batchId,
            'quantity_base':quantity,'entered_quantity':quantity,
            'unit_name_snapshot':baseUnit,'factor_to_base_snapshot':1.0,
          });
        }else{
          final batches=await txn.rawQuery("""
            SELECT b.*,
              b.received_quantity_base-COALESCE((
                SELECT SUM(CASE
                  WHEN sm.direction='OUT' THEN a.quantity_base
                  WHEN sm.direction='IN' AND sd.kind IN ('return_in','adjustment') THEN -a.quantity_base
                  ELSE 0 END)
                FROM stock_movement_allocations a
                JOIN stock_movements sm ON sm.id=a.stock_movement_id
                JOIN documents sd ON sd.id=sm.document_id
                WHERE a.batch_id=b.id
              ),0) available_base
            FROM stock_batches b WHERE b.product_id=?
            ORDER BY CASE WHEN b.expiry_date IS NULL THEN 1 ELSE 0 END,b.expiry_date,b.created_at,b.id
          """,[line['product_id']]);
          final available=batches.fold<double>(0,(sum,b)=>sum+(b['available_base'] as num).toDouble());
          if(available+0.000001<quantity) throw StateError('Physical count would make stock negative for ${product['name']}');
          var remaining=quantity;
          for(final batch in batches){
            if(remaining<=0.000001)break;
            final batchAvailable=(batch['available_base'] as num).toDouble();
            if(batchAvailable<=0)continue;
            final take=batchAvailable<remaining?batchAvailable:remaining;
            await txn.insert('stock_movement_allocations',{
              'stock_movement_id':movementId,'batch_id':batch['id'],
              'quantity_base':take,'entered_quantity':take,
              'unit_name_snapshot':baseUnit,'factor_to_base_snapshot':1.0,
            });
            remaining-=take;
          }
        }
      }
      if(documentId!=null){
        await txn.insert('approval_history',{
          'document_id':documentId,'action':'approved','actor_id':approvedBy,
          'actor_name_snapshot':'User #$approvedBy',
          'notes':'Approved physical stocktake session #$sessionId',
          'created_at':now,
        });
        await txn.insert('audit_log',{
          'entity_type':'stocktake_session','entity_id':sessionId,
          'action':'approved','actor_id':approvedBy,
          'details':'Stock adjustment document #$documentId',
          'created_at':now,
        });
      }
      await txn.update('stocktake_sessions',{
        'status':'approved','completed_at':now,
        'adjustment_document_id':documentId,'approved_by':approvedBy,'approved_at':now,
      },where:'id=?',whereArgs:[sessionId]);
    });
  }
}
