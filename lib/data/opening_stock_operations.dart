import 'wms_database.dart';
import 'device_identity.dart';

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


  /// Imports opening stock rows into a draft session. Expected columns:
  /// product_code, product_name, unit_name, quantity, unit_cost, expiry_date.
  /// Each valid row is inserted independently; invalid rows are reported.
  Future<Map<String,Object?>> importOpeningStockRows({
    required int sessionId,
    required List<Map<String,String>> rows,
  }) async {
    final db=await database;
    var inserted=0, skipped=0;
    final errors=<String>[];
    await db.transaction((txn) async {
      final sessions=await txn.query('opening_stock_sessions',where:'id=?',whereArgs:[sessionId],limit:1);
      if(sessions.isEmpty || sessions.first['status']!='draft') {
        throw StateError('Only a draft opening stock session can receive imported rows');
      }

      // Load the product and unit catalog once instead of issuing 2-3 SQL
      // queries for every spreadsheet row.
      final products=await txn.query('products',columns:['id','code','name','is_active'],where:'is_active=1');
      final productsByCode=<String,List<Map<String,Object?>>>{};
      final productsByName=<String,List<Map<String,Object?>>>{};
      for(final product in products) {
        final code=(product['code']??'').toString().trim().toLowerCase();
        final name=(product['name']??'').toString().trim().toLowerCase();
        if(code.isNotEmpty) (productsByCode[code]??=<Map<String,Object?>>[]).add(product);
        if(name.isNotEmpty) (productsByName[name]??=<Map<String,Object?>>[]).add(product);
      }
      final units=await txn.query('product_units',columns:['id','product_id','unit_name','factor_to_base','is_active'],where:'is_active=1');
      final unitsByProductAndName=<String,List<Map<String,Object?>>>{};
      for(final unit in units) {
        final key='${unit['product_id']}::${unit['unit_name'].toString().trim().toLowerCase()}';
        (unitsByProductAndName[key]??=<Map<String,Object?>>[]).add(unit);
      }

      final batch=txn.batch();
      final now=DateTime.now().toIso8601String();
      for(var i=0;i<rows.length;i++) {
        final row=rows[i];
        try {
          final code=(row['product_code']??row['code']??'').trim().toLowerCase();
          final name=(row['product_name']??row['name']??'').trim().toLowerCase();
          final unitName=(row['unit_name']??row['unit']??'').trim();
          final quantity=double.tryParse((row['quantity']??'').trim().replaceAll(',','.'));
          final cost=double.tryParse((row['unit_cost']??row['cost']??'').trim().replaceAll(',','.'));
          final expiry=(row['expiry_date']??'').trim();
          if(code.isEmpty && name.isEmpty) throw const FormatException('product_code or product_name is required');
          if(unitName.isEmpty) throw const FormatException('unit_name is required');
          if(quantity==null || !quantity.isFinite || quantity<=0) throw const FormatException('quantity must be greater than zero');
          if(cost==null || !cost.isFinite || cost<0) throw const FormatException('unit_cost must be zero or greater');
          if(expiry.isNotEmpty && DateTime.tryParse(expiry)==null) throw const FormatException('expiry_date must use YYYY-MM-DD');

          var matches=code.isEmpty? <Map<String,Object?>>[] : (productsByCode[code]??[]);
          if(matches.isEmpty && name.isNotEmpty) matches=productsByName[name]??[];
          if(matches.length!=1) throw StateError(matches.isEmpty?'product not found':'product code/name is ambiguous');
          final product=matches.first;
          final unitKey='${product['id']}::${unitName.toLowerCase()}';
          final matchingUnits=unitsByProductAndName[unitKey]??[];
          if(matchingUnits.length!=1) throw StateError('unit not found or ambiguous for product');
          final factor=(matchingUnits.first['factor_to_base'] as num).toDouble();
          batch.insert('opening_stock_lines',{
            'session_id':sessionId,'product_id':product['id'],
            'product_name_snapshot':product['name'],'unit_name_snapshot':unitName,
            'entered_quantity':quantity,'factor_to_base_snapshot':factor,
            'base_quantity':quantity*factor,'unit_cost_minor':(cost*1000).round(),
            'expiry_date':expiry.isEmpty?null:expiry,'created_at':now,
          });
          inserted++;
        } catch(e) {
          skipped++;
          // Keep the dialog bounded if a large file contains many bad rows.
          if(errors.length<100) errors.add('Row ${i+2}: ${e.toString()}');
        }
      }
      await batch.commit(noResult:true);
    });
    return {
      'inserted':inserted,'skipped':skipped,'errors':errors,
      'errors_truncated':skipped>errors.length,
    };
  }


  Future<void> approveOpeningStockSession({
    required int sessionId,
    required int approvedBy,
  }) async {
    final originDeviceId = (await DeviceIdentity.loadOrCreate()).deviceId;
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
      final locations=await txn.query('stock_locations',
        columns:['id'],where:'code=? AND is_active=1',
        whereArgs:['COMMERCIAL_MAIN'],limit:1);
      if(locations.isEmpty) throw StateError('Commercial stock location is not configured');
      final stockLocationId=locations.first['id'] as int;
      final documentId=await txn.insert('documents',{
        'document_no':'OPEN-STOCK-${DateTime.now().microsecondsSinceEpoch}',
        'kind':'receipt','document_type':'opening_stock','status':'draft',
        'party_type':'warehouse','party_name_snapshot':'Opening inventory',
        'notes':session['notes'] ?? 'Opening inventory',
        'stock_location_id':stockLocationId,
        'created_by':session['created_by'] ?? approvedBy,'created_at':postedAt,
      });
      // Use four SQLite batches instead of thousands of awaited round trips.
      final lineBatch=txn.batch();
      for(final line in lines) {
        lineBatch.insert('document_lines',{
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
      }
      final lineIds=(await lineBatch.commit()).map((id)=>(id as num).toInt()).toList();

      await enqueueDocumentSnapshotForSync(
        transaction:txn,documentId:documentId,originDeviceId:originDeviceId,
        transactionType:'document.draft_created',
        actorUserId:(session['created_by'] as int?) ?? approvedBy,
      );

      final movementBatch=txn.batch();
      for(var i=0;i<lines.length;i++) {
        final line=lines[i];
        movementBatch.insert('stock_movements',{
          'document_id':documentId,'document_line_id':lineIds[i],
          'product_id':line['product_id'],'direction':'IN',
          'quantity_base':line['base_quantity'],
          'created_by':approvedBy,'stock_location_id':stockLocationId,'created_at':postedAt,
        });
      }
      final movementIds=(await movementBatch.commit()).map((id)=>(id as num).toInt()).toList();

      final stockBatch=txn.batch();
      for(var i=0;i<lines.length;i++) {
        final line=lines[i];
        stockBatch.insert('stock_batches',{
          'product_id':line['product_id'],'receipt_document_id':documentId,
          'receipt_document_line_id':lineIds[i],'stock_location_id':stockLocationId,
          'expiry_date':line['expiry_date'],
          'received_quantity_base':line['base_quantity'],
          'received_quantity':line['entered_quantity'],
          'unit_name_snapshot':line['unit_name_snapshot'],
          'factor_to_base_snapshot':line['factor_to_base_snapshot'],
          'created_at':postedAt,
        });
      }
      final batchIds=(await stockBatch.commit()).map((id)=>(id as num).toInt()).toList();

      final allocationBatch=txn.batch();
      for(var i=0;i<lines.length;i++) {
        final line=lines[i];
        allocationBatch.insert('stock_movement_allocations',{
          'stock_movement_id':movementIds[i],'batch_id':batchIds[i],
          'quantity_base':line['base_quantity'],
          'entered_quantity':line['entered_quantity'],
          'unit_name_snapshot':line['unit_name_snapshot'],
          'factor_to_base_snapshot':line['factor_to_base_snapshot'],
        });
      }
      await allocationBatch.commit(noResult:true);

      await txn.update('documents',{
        'status':'approved','submitted_at':postedAt,
        'approved_by':approvedBy,'approved_at':postedAt,
      },where:'id=?',whereArgs:[documentId]);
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
      await enqueueDocumentSnapshotForSync(
        transaction:txn,documentId:documentId,originDeviceId:originDeviceId,
        transactionType:'document.approved',actorUserId:approvedBy,
      );
      await txn.update('opening_stock_sessions',{
        'status':'approved','document_id':documentId,
        'approved_by':approvedBy,'approved_at':now,
      },where:'id=?',whereArgs:[sessionId]);
    });
  }
}
