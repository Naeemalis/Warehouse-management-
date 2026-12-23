import 'wms_database.dart';

extension WmsStocktakeOperations on WmsDatabase {
  Future<int> createStocktakeSession({required int createdBy,String? notes}) async {
    final db=await database;
    return db.transaction((txn) async {
      final now=DateTime.now().toIso8601String();
      final sessionId=await txn.insert('stocktake_sessions',{
        'session_no':'STK-${DateTime.now().microsecondsSinceEpoch}',
        'status':'draft','started_at':now,'notes':notes,'created_by':createdBy,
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
        (SELECT COUNT(*) FROM stocktake_lines l WHERE l.session_id=s.id AND l.counted_quantity_base IS NOT NULL) counted_count,
        (SELECT r.status FROM stocktake_adjustment_reviews r WHERE r.session_id=s.id LIMIT 1) review_status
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

  Future<Map<String,Object?>?> stocktakeAdjustmentReview(int sessionId) async {
    final db=await database;
    final rows=await db.query('stocktake_adjustment_reviews',where:'session_id=?',whereArgs:[sessionId],limit:1);
    if(rows.isEmpty)return null;
    final review=Map<String,Object?>.from(rows.first);
    review['lines']=await db.rawQuery("""
      SELECT rl.*,p.name,p.base_unit_name FROM stocktake_adjustment_review_lines rl
      JOIN stocktake_lines sl ON sl.id=rl.stocktake_line_id
      JOIN products p ON p.id=sl.product_id
      WHERE rl.review_id=? ORDER BY p.name COLLATE NOCASE
    """,[review['id']]);
    return review;
  }

  Future<void> recordStocktakeCount({
    required int lineId,required double countedQuantityBase,
    required int countedBy,String? notes,
  }) async {
    if(!countedQuantityBase.isFinite || countedQuantityBase<0) throw ArgumentError('Counted quantity must be a finite non-negative number');
    final db=await database;
    await db.transaction((txn) async {
      final rows=await txn.rawQuery("""
        SELECT l.id,l.session_id,s.status FROM stocktake_lines l
        JOIN stocktake_sessions s ON s.id=l.session_id WHERE l.id=?
      """,[lineId]);
      if(rows.isEmpty || rows.first['status']!='draft') throw StateError('Only draft stocktake lines can be edited');
      final review=await txn.query('stocktake_adjustment_reviews',where:'session_id=?',whereArgs:[rows.first['session_id']],limit:1);
      if(review.isNotEmpty && review.first['status']=='approved') throw StateError('An approved stocktake cannot be changed');
      if(review.isNotEmpty){
        await txn.delete('stocktake_adjustment_review_lines',where:'review_id=?',whereArgs:[review.first['id']]);
        await txn.delete('stocktake_adjustment_reviews',where:'id=?',whereArgs:[review.first['id']]);
      }
      final line=(await txn.query('stocktake_lines',where:'id=?',whereArgs:[lineId],limit:1)).first;
      final expected=(line['expected_quantity_base'] as num).toDouble();
      final movementRows=await txn.rawQuery('SELECT COALESCE(MAX(id),0) AS latest_id FROM stock_movements WHERE product_id=?',[line['product_id']]);
      await txn.update('stocktake_lines',{
        'counted_movement_id_snapshot':(movementRows.first['latest_id'] as num).toInt(),
        'counted_quantity_base':countedQuantityBase,
        'variance_quantity_base':countedQuantityBase-expected,
        'counted_by':countedBy,'counted_at':DateTime.now().toIso8601String(),'notes':notes,
      },where:'id=?',whereArgs:[lineId]);
    });
  }

  Future<int> prepareStocktakeAdjustment({required int sessionId,required int preparedBy}) async {
    final db=await database;
    return db.transaction((txn) async {
      final sessions=await txn.query('stocktake_sessions',where:'id=?',whereArgs:[sessionId],limit:1);
      if(sessions.isEmpty || sessions.first['status']!='draft') throw StateError('Only a draft stocktake can be prepared');
      final existing=await txn.query('stocktake_adjustment_reviews',where:'session_id=?',whereArgs:[sessionId],limit:1);
      if(existing.isNotEmpty && existing.first['status']=='approved') throw StateError('This stocktake already has an approved review');
      if(existing.isNotEmpty){
        await txn.delete('stocktake_adjustment_review_lines',where:'review_id=?',whereArgs:[existing.first['id']]);
        await txn.delete('stocktake_adjustment_reviews',where:'id=?',whereArgs:[existing.first['id']]);
      }
      final lines=await txn.query('stocktake_lines',where:'session_id=?',whereArgs:[sessionId],orderBy:'product_id');
      if(lines.isEmpty || lines.any((l)=>l['counted_quantity_base']==null)) throw StateError('Count every product before preparing the adjustment');
      int shortageTotal=0,surplusTotal=0;
      final now=DateTime.now().toIso8601String();
      final reviewId=await txn.insert('stocktake_adjustment_reviews',{
        'session_id':sessionId,'status':'reviewed','created_by':preparedBy,'created_at':now,
      });
      for(final line in lines){
        final productId=line['product_id'] as int;
        final expected=(line['expected_quantity_base'] as num).toDouble();
        final actual=(line['counted_quantity_base'] as num).toDouble();
        final variance=actual-expected;
        final currentRows=await txn.rawQuery("""
          SELECT COALESCE(SUM(CASE WHEN direction='IN' THEN quantity_base ELSE -quantity_base END),0) quantity
          FROM stock_movements WHERE product_id=?
        """,[productId]);
        final current=(currentRows.first['quantity'] as num).toDouble();
        final movementRows=await txn.rawQuery('SELECT COALESCE(MAX(id),0) AS latest_id FROM stock_movements WHERE product_id=?',[productId]);
        final countedMovementId=(line['counted_movement_id_snapshot'] as num?)?.toInt();
        if(countedMovementId==null || countedMovementId!=(movementRows.first['latest_id'] as num).toInt()) throw StateError('A stock movement occurred after counting product #$productId. Count it again before review.');
        if((current-expected).abs()>0.000001) throw StateError('Stock balance changed for product #$productId. Refresh the count before review.');
        if(variance.abs()<=0.000001) continue;
        var costMinor=0;
        var method='';
        if(variance<0){
          method='FIFO';
          final batches=await txn.rawQuery("""
            SELECT b.*,
              b.received_quantity_base-COALESCE((
                SELECT SUM(CASE WHEN sm.direction='OUT' THEN a.quantity_base
                  WHEN sm.direction='IN' AND sd.kind IN ('return_in','adjustment') THEN -a.quantity_base
                  ELSE 0 END)
                FROM stock_movement_allocations a
                JOIN stock_movements sm ON sm.id=a.stock_movement_id
                JOIN documents sd ON sd.id=sm.document_id
                WHERE a.batch_id=b.id
              ),0) available_base
            FROM stock_batches b WHERE b.product_id=?
            ORDER BY b.created_at,b.id
          """,[productId]);
          var remaining=variance.abs();
          for(final batch in batches){
            if(remaining<=0.000001)break;
            final available=(batch['available_base'] as num).toDouble();
            if(available<=0)continue;
            final take=available<remaining?available:remaining;
            final receipt=await txn.query('document_lines',columns:['unit_price_minor','factor_to_base_snapshot'],where:'id=?',whereArgs:[batch['receipt_document_line_id']],limit:1);
            if(receipt.isEmpty) throw StateError('Missing receipt cost for product #$productId, batch #${batch['id']}');
            final unitCost=(receipt.first['unit_price_minor'] as num).toDouble();
            final factor=(receipt.first['factor_to_base_snapshot'] as num).toDouble();
            if(unitCost<=0 || factor<=0) throw StateError('No valid recorded FIFO cost for product #$productId, batch #${batch['id']}');
            costMinor+=(take*unitCost/factor).round();
            remaining-=take;
          }
          if(remaining>0.000001) throw StateError('FIFO batches do not cover the shortage for product #$productId');
          shortageTotal+=costMinor;
        }else{
          method='LAST_PURCHASE_COST';
          final receipt=await txn.rawQuery("""
            SELECT l.unit_price_minor,l.factor_to_base_snapshot
            FROM document_lines l JOIN documents d ON d.id=l.document_id
            WHERE l.product_id=? AND d.kind='receipt'
              AND l.unit_price_minor>0 AND l.factor_to_base_snapshot>0
            ORDER BY d.created_at DESC,l.id DESC LIMIT 1
          """,[productId]);
          if(receipt.isEmpty) throw StateError('No documented purchase cost for surplus product #$productId');
          costMinor=(variance*(receipt.first['unit_price_minor'] as num).toDouble()/(receipt.first['factor_to_base_snapshot'] as num).toDouble()).round();
          surplusTotal+=costMinor;
        }
        if(costMinor<=0) throw StateError('Calculated adjustment cost is zero for product #$productId');
        await txn.insert('stocktake_adjustment_review_lines',{
          'review_id':reviewId,'stocktake_line_id':line['id'],
          'variance_quantity_base':variance,'cost_minor':costMinor,'valuation_method':method,
        });
      }
      await txn.update('stocktake_adjustment_reviews',{
        'shortage_cost_minor':shortageTotal,'surplus_cost_minor':surplusTotal,
      },where:'id=?',whereArgs:[reviewId]);
      return reviewId;
    });
  }

  Future<void> approveStocktakeSession({required int sessionId,required int approvedBy}) async {
    final db=await database;
    await db.transaction((txn) async {
      final sessions=await txn.query('stocktake_sessions',where:'id=?',whereArgs:[sessionId],limit:1);
      if(sessions.isEmpty || sessions.first['status']!='draft') throw StateError('Only draft stocktake sessions can be approved');
      final reviews=await txn.query('stocktake_adjustment_reviews',where:"session_id=? AND status='reviewed'",whereArgs:[sessionId],limit:1);
      if(reviews.isEmpty) throw StateError('Prepare and review the stock adjustment before final approval');
      final review=reviews.first;
      final lines=await txn.query('stocktake_lines',where:'session_id=?',whereArgs:[sessionId],orderBy:'product_id');
      if(lines.isEmpty || lines.any((l)=>l['counted_quantity_base']==null)) throw StateError('Every stocktake item must be counted before approval');
      final reviewLines=await txn.query('stocktake_adjustment_review_lines',where:'review_id=?',whereArgs:[review['id']]);
      final byLine={for(final item in reviewLines)item['stocktake_line_id']:item};
      final now=DateTime.now().toIso8601String();
      int? documentId;
      if(reviewLines.isNotEmpty){
        documentId=await txn.insert('documents',{
          'document_no':'STK-ADJ-$sessionId-${DateTime.now().microsecondsSinceEpoch}',
          'kind':'adjustment','document_type':'standard','status':'approved',
          'party_type':'warehouse','party_name_snapshot':'Physical stocktake adjustment',
          'notes':'Stocktake session #$sessionId','created_by':approvedBy,
          'created_at':now,'submitted_at':now,'approved_by':approvedBy,'approved_at':now,
        });
      }
      for(final line in lines){
        final productId=line['product_id'] as int;
        final expected=(line['expected_quantity_base'] as num).toDouble();
        final actual=(line['counted_quantity_base'] as num).toDouble();
        final currentRows=await txn.rawQuery("""
          SELECT COALESCE(SUM(CASE WHEN direction='IN' THEN quantity_base ELSE -quantity_base END),0) quantity
          FROM stock_movements WHERE product_id=?
        """,[productId]);
        final movementRows=await txn.rawQuery('SELECT COALESCE(MAX(id),0) AS latest_id FROM stock_movements WHERE product_id=?',[productId]);
        final countedMovementId=(line['counted_movement_id_snapshot'] as num?)?.toInt();
        if(countedMovementId==null || countedMovementId!=(movementRows.first['latest_id'] as num).toInt()) {
          throw StateError('A stock movement occurred after counting product #$productId. Recount and prepare the adjustment again.');
        }
        if((((currentRows.first['quantity'] as num).toDouble())-expected).abs()>0.000001) {
          throw StateError('Stock balance changed since review for product #$productId. Recount and prepare the adjustment again.');
        }
        final variance=actual-expected;
        if(variance.abs()<=0.000001)continue;
        final reviewLine=byLine[line['id']];
        if(reviewLine==null || ((reviewLine['variance_quantity_base'] as num).toDouble()-variance).abs()>0.000001) {
          throw StateError('The reviewed adjustment no longer matches the counted quantity');
        }
        final productRows=await txn.query('products',where:'id=?',whereArgs:[productId],limit:1);
        if(productRows.isEmpty) throw StateError('Stocktake product no longer exists');
        final product=productRows.first;
        final quantity=variance.abs();
        final baseUnit=product['base_unit_name'] as String;
        final costMinor=reviewLine['cost_minor'] as int;
        final unitCostMinor=(costMinor/quantity).round();
        final lineId=await txn.insert('document_lines',{
          'document_id':documentId,'product_id':productId,
          'product_name_snapshot':product['name'],'unit_name_snapshot':baseUnit,
          'entered_quantity':quantity,'factor_to_base_snapshot':1.0,
          'base_quantity':quantity,'unit_price_minor':unitCostMinor,
          'packaging_note':'Physical stocktake variance; ${reviewLine['valuation_method']} valuation',
          'created_at':now,
        });
        final movementId=await txn.insert('stock_movements',{
          'document_id':documentId,'document_line_id':lineId,
          'product_id':productId,'direction':variance>0?'IN':'OUT',
          'quantity_base':quantity,'created_by':approvedBy,'created_at':now,
        });
        if(variance>0){
          await txn.insert('stock_batches',{
            'product_id':productId,'receipt_document_id':documentId,
            'receipt_document_line_id':lineId,'expiry_date':null,
            'received_quantity_base':quantity,'received_quantity':quantity,
            'unit_name_snapshot':baseUnit,'factor_to_base_snapshot':1.0,'created_at':now,
          });
        }else{
          final batches=await txn.rawQuery("""
            SELECT b.*,
              b.received_quantity_base-COALESCE((
                SELECT SUM(CASE WHEN sm.direction='OUT' THEN a.quantity_base
                  WHEN sm.direction='IN' AND sd.kind IN ('return_in','adjustment') THEN -a.quantity_base
                  ELSE 0 END)
                FROM stock_movement_allocations a
                JOIN stock_movements sm ON sm.id=a.stock_movement_id
                JOIN documents sd ON sd.id=sm.document_id
                WHERE a.batch_id=b.id
              ),0) available_base
            FROM stock_batches b WHERE b.product_id=?
            ORDER BY b.created_at,b.id
          """,[productId]);
          var remaining=quantity;
          for(final batch in batches){
            if(remaining<=0.000001)break;
            final available=(batch['available_base'] as num).toDouble();
            if(available<=0)continue;
            final take=available<remaining?available:remaining;
            await txn.insert('stock_movement_allocations',{
              'stock_movement_id':movementId,'batch_id':batch['id'],
              'quantity_base':take,'entered_quantity':take,
              'unit_name_snapshot':baseUnit,'factor_to_base_snapshot':1.0,
            });
            remaining-=take;
          }
          if(remaining>0.000001)throw StateError('Insufficient batch balance during final approval for product #$productId');
        }
      }
      final shortage=review['shortage_cost_minor'] as int;
      final surplus=review['surplus_cost_minor'] as int;
      int? journalId;
      if(shortage>0 || surplus>0){
        journalId=await txn.insert('accounting_journals',{
          'journal_no':'J-STK-$sessionId','entry_date':now.substring(0,10),
          'source_type':'stocktake_adjustment','source_id':sessionId,
          'description':'Physical stocktake adjustment #$sessionId',
          'status':'posted','created_by':approvedBy,'approved_by':approvedBy,
          'posted_at':now,'created_at':now,
        });
        if(shortage>0){
          await txn.insert('accounting_journal_lines',{
            'journal_id':journalId,'account_code':'5400','account_name_snapshot':'Inventory shortage expense',
            'debit_minor':shortage,'credit_minor':0,'description':'FIFO-valued stocktake shortage',
          });
          await txn.insert('accounting_journal_lines',{
            'journal_id':journalId,'account_code':'1300','account_name_snapshot':'Inventory',
            'debit_minor':0,'credit_minor':shortage,'description':'Inventory reduction from stocktake',
          });
        }
        if(surplus>0){
          await txn.insert('accounting_journal_lines',{
            'journal_id':journalId,'account_code':'1300','account_name_snapshot':'Inventory',
            'debit_minor':surplus,'credit_minor':0,'description':'Inventory increase from stocktake',
          });
          await txn.insert('accounting_journal_lines',{
            'journal_id':journalId,'account_code':'4200','account_name_snapshot':'Inventory adjustment gain',
            'debit_minor':0,'credit_minor':surplus,'description':'Surplus valued at last documented purchase cost',
          });
        }
        final totals=await txn.rawQuery("""
          SELECT COALESCE(SUM(debit_minor),0) debits,COALESCE(SUM(credit_minor),0) credits
          FROM accounting_journal_lines WHERE journal_id=?
        """,[journalId]);
        if(totals.first['debits']!=totals.first['credits'])throw StateError('Stocktake journal is not balanced');
      }
      if(documentId!=null){
        await txn.insert('approval_history',{
          'document_id':documentId,'action':'approved','actor_id':approvedBy,
          'actor_name_snapshot':'User #$approvedBy',
          'notes':'Approved physical stocktake session #$sessionId; journal #${journalId??'none'}',
          'created_at':now,
        });
      }
      await txn.update('stocktake_adjustment_reviews',{
        'status':'approved','approved_by':approvedBy,'approved_at':now,
      },where:'id=?',whereArgs:[review['id']]);
      await txn.insert('audit_log',{
        'entity_type':'stocktake_session','entity_id':sessionId,
        'action':'approved','actor_id':approvedBy,
        'details':'Stock adjustment document #${documentId??'none'}; journal #${journalId??'none'}',
        'created_at':now,
      });
      await txn.update('stocktake_sessions',{
        'status':'approved','completed_at':now,
        'adjustment_document_id':documentId,'approved_by':approvedBy,'approved_at':now,
      },where:'id=?',whereArgs:[sessionId]);
    });
  }
}
