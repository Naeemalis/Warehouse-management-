import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:sqflite/sqflite.dart';
import 'wms_database.dart';

String _hrPinHash(String salt, String value) => sha256.convert(utf8.encode('$salt:$value')).toString();
String _hrPinSalt() => List<int>.generate(16, (_) => Random.secure().nextInt(256)).map((v) => v.toRadixString(16).padLeft(2,'0')).join();

extension WmsHrOperations on WmsDatabase {
  Future<String> hrDeviceIdentity() async {
    final db = await database;
    final rows = await db.query('app_settings', columns:['setting_value'],
      where:'setting_key=?', whereArgs:['hr_device_identity'], limit:1);
    if (rows.isNotEmpty) return rows.first['setting_value'] as String;
    final token = List<int>.generate(24, (_) => Random.secure().nextInt(256))
      .map((v) => v.toRadixString(16).padLeft(2,'0')).join();
    final identity = 'hr-$token';
    await db.insert('app_settings', {
      'setting_key':'hr_device_identity','setting_value':identity,
    }, conflictAlgorithm:ConflictAlgorithm.ignore);
    final saved = await db.query('app_settings', columns:['setting_value'],
      where:'setting_key=?', whereArgs:['hr_device_identity'], limit:1);
    return saved.first['setting_value'] as String;
  }

  Future<List<Map<String,Object?>>> hrEmployees({bool activeOnly = true}) async {
    final db = await database;
    return db.rawQuery('''
      SELECT e.*, d.name AS department_name
      FROM hr_employees e
      LEFT JOIN departments d ON d.id=e.department_id
      ${activeOnly ? 'WHERE e.is_active=1' : ''}
      ORDER BY e.full_name COLLATE NOCASE
    ''');
  }

  Future<int> addHrEmployee({
    required String employeeNo,
    required String fullName,
    required String attendancePin,
    required String payType,
    required int baseSalaryMinor,
    String? phone,
    String? address,
    String? jobTitle,
    int? departmentId,
    String? hireDate,
    String? notes,
  }) async {
    if (employeeNo.trim().isEmpty || fullName.trim().isEmpty) {
      throw ArgumentError('Employee number and full name are required');
    }
    if (attendancePin.length < 4) throw ArgumentError('Attendance PIN must contain at least 4 digits');
    if (!RegExp(r'^\\d+$').hasMatch(attendancePin)) throw ArgumentError('Attendance PIN must contain digits only');
    if (!['monthly','daily'].contains(payType)) throw ArgumentError('Unsupported pay type');
    if (baseSalaryMinor < 0) throw ArgumentError('Salary cannot be negative');
    final db = await database;
    final now = DateTime.now().toIso8601String();
    final pinSalt = _hrPinSalt();
    return db.insert('hr_employees', {
      'employee_no': employeeNo.trim(),
      'full_name': fullName.trim(),
      'attendance_pin_hash': _hrPinHash(pinSalt, attendancePin),
      'attendance_pin_salt': pinSalt,
      'pay_type': payType,
      'base_salary_minor': baseSalaryMinor,
      'phone': phone?.trim(),
      'address': address?.trim(),
      'job_title': jobTitle?.trim(),
      'department_id': departmentId,
      'hire_date': hireDate ?? now.substring(0,10),
      'notes': notes?.trim(),
      'created_at': now,
      'updated_at': now,
    });
  }

  Future<int> registerHrDevice({required String deviceKey, required String label}) async {
    if (deviceKey.trim().isEmpty || label.trim().isEmpty) {
      throw ArgumentError('Device key and label are required');
    }
    final db = await database;
    return db.insert('hr_device_registry', {
      'device_key': deviceKey.trim(),
      'device_label': label.trim(),
      'created_at': DateTime.now().toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  Future<void> approveHrDevice({required int deviceId, required int approverId}) async {
    final db = await database;
    final changed = await db.update('hr_device_registry', {
      'is_approved': 1,
      'approved_by': approverId,
      'approved_at': DateTime.now().toIso8601String(),
    }, where: 'id=?', whereArgs: [deviceId]);
    if (changed != 1) throw StateError('Attendance device not found');
  }

  Future<List<Map<String,Object?>>> pendingHrDevices() async {
    final db = await database;
    return db.query('hr_device_registry', where: 'is_approved=0', orderBy: 'created_at');
  }

  Future<Map<String,Object?>> recordHrAttendance({
    required String employeeNo,
    required String pin,
    required String deviceKey,
    required String eventType,
  }) async {
    if (!['check_in','check_out'].contains(eventType)) throw ArgumentError('Invalid attendance event');
    final db = await database;
    return db.transaction((txn) async {
      final devices = await txn.query('hr_device_registry',
        where: 'device_key=? AND is_approved=1', whereArgs: [deviceKey], limit: 1);
      if (devices.isEmpty) throw StateError('This attendance device is not approved by the organization');
      final employees = await txn.query('hr_employees',
        where: 'employee_no=? AND is_active=1', whereArgs: [employeeNo.trim()], limit: 1);
      if (employees.isEmpty) throw StateError('Employee number is invalid or employee is inactive');
      final employee = employees.first;
      if (employee['attendance_pin_hash'] != _hrPinHash(employee['attendance_pin_salt'] as String, pin)) {
        throw StateError('Incorrect attendance PIN');
      }
      final employeeId = employee['id'] as int;
      final last = await txn.query('hr_attendance_events',
        where: 'employee_id=?', whereArgs: [employeeId], orderBy: 'event_at DESC, id DESC', limit: 1);
      if (last.isNotEmpty && last.first['event_type'] == 'check_in') {
        final lastAt = DateTime.parse(last.first['event_at'] as String);
        final nowLocal = DateTime.now();
        final sameDay = lastAt.year == nowLocal.year && lastAt.month == nowLocal.month && lastAt.day == nowLocal.day;
        if (!sameDay) {
          throw StateError('A previous attendance session is still open; contact the administrator to correct it');
        }
        if (eventType == 'check_in') throw StateError('You are already checked in; check out first');
      } else if (eventType == 'check_out') {
        throw StateError('No open attendance session was found');
      }
      final now = DateTime.now().toIso8601String();
      final id = await txn.insert('hr_attendance_events', {
        'employee_id': employeeId,
        'event_type': eventType,
        'event_at': now,
        'device_key': deviceKey,
        'device_label': devices.first['device_label'],
        'source': 'employee_device',
        'created_at': now,
      });
      return {'id': id, 'employee_name': employee['full_name'], 'employee_no': employeeNo, 'event_type': eventType, 'event_at': now};
    });
  }

  Future<List<Map<String,Object?>>> hrAttendanceEvents({
    DateTime? from,
    DateTime? untilExclusive,
    int? employeeId,
  }) async {
    final db = await database;
    final where = <String>[];
    final args = <Object?>[];
    if (employeeId != null) { where.add('a.employee_id=?'); args.add(employeeId); }
    if (from != null) { where.add('a.event_at>=?'); args.add(from.toIso8601String()); }
    if (untilExclusive != null) { where.add('a.event_at<?'); args.add(untilExclusive.toIso8601String()); }
    return db.rawQuery('''
      SELECT a.*,e.employee_no,e.full_name
      FROM hr_attendance_events a JOIN hr_employees e ON e.id=a.employee_id
      ${where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}'}
      ORDER BY a.event_at DESC
    ''', args);
  }

  Future<List<Map<String,Object?>>> inventoryConditionSummary() async {
    final db = await database;
    return db.rawQuery('''
      SELECT p.id,p.name,p.base_unit_name,p.min_stock_base,
        COALESCE((SELECT SUM(CASE WHEN m.direction='IN' THEN m.quantity_base ELSE -m.quantity_base END)
          FROM stock_movements m WHERE m.product_id=p.id),0) AS stock_base,
        (SELECT MIN(b.expiry_date) FROM stock_batches b
          WHERE b.product_id=p.id AND b.expiry_date IS NOT NULL
          AND b.received_quantity_base-COALESCE((SELECT SUM(CASE
            WHEN sm.direction='OUT' THEN a.quantity_base
            WHEN sm.direction='IN' AND sd.kind IN ('return_in','adjustment') THEN -a.quantity_base
            ELSE 0 END)
            FROM stock_movement_allocations a
            JOIN stock_movements sm ON sm.id=a.stock_movement_id
            JOIN documents sd ON sd.id=sm.document_id
            WHERE a.batch_id=b.id),0)>0) AS nearest_expiry_date,
        (SELECT MAX(m.created_at) FROM stock_movements m
          WHERE m.product_id=p.id) AS last_activity_at,
        COALESCE((SELECT SUM(CASE WHEN action='flag' AND condition_type='damaged' THEN quantity_base
          WHEN action='write_off' AND condition_type='damaged' THEN -quantity_base ELSE 0 END)
          FROM hr_inventory_condition_events c WHERE c.product_id=p.id),0) AS damaged_flagged_base
      FROM products p WHERE p.is_active=1 ORDER BY p.name COLLATE NOCASE
    ''');
  }

  Future<void> writeOffDamagedInventory({
    required int productId,
    required double quantityBase,
    required int approvedBy,
    required String reason,
  }) async {
    if (quantityBase <= 0) throw ArgumentError('Quantity must be greater than zero');
    final db = await database;
    await db.transaction((txn) async {
      final flaggedRows = await txn.rawQuery('''
        SELECT COALESCE(SUM(CASE WHEN action='flag' THEN quantity_base
          WHEN action IN ('write_off','restore') THEN -quantity_base ELSE 0 END),0) flagged
        FROM hr_inventory_condition_events
        WHERE product_id=? AND condition_type='damaged'
      ''',[productId]);
      final flagged = (flaggedRows.first['flagged'] as num).toDouble();
      if (quantityBase > flagged + 0.000001) {
        throw StateError('Write-off quantity exceeds the damaged quantity already recorded');
      }
      final products = await txn.query('products',where:'id=? AND is_active=1',whereArgs:[productId],limit:1);
      if (products.isEmpty) throw StateError('Product not found');
      final product = products.first;
      final batches = await txn.rawQuery('''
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
      ''',[productId]);
      var availableTotal = batches.fold<double>(0,(sum,b)=>sum+(b['available_base'] as num).toDouble());
      if (quantityBase > availableTotal + 0.000001) {
        throw StateError('Damaged quantity exceeds the physically available batch balance');
      }
      final now = DateTime.now().toIso8601String();
      final documentId = await txn.insert('documents',{
        'document_no':'DMG-WO-${DateTime.now().microsecondsSinceEpoch}',
        'kind':'adjustment','document_type':'standard','status':'approved',
        'party_type':'warehouse','party_name_snapshot':'Damaged stock write-off',
        'notes':reason.trim(),'created_by':approvedBy,'created_at':now,
        'submitted_at':now,'approved_by':approvedBy,'approved_at':now,
      });
      final baseUnit = product['base_unit_name'] as String;
      final lineId = await txn.insert('document_lines',{
        'document_id':documentId,'product_id':productId,
        'product_name_snapshot':product['name'],'unit_name_snapshot':baseUnit,
        'entered_quantity':quantityBase,'factor_to_base_snapshot':1.0,
        'base_quantity':quantityBase,'unit_price_minor':0,
        'packaging_note':'Damaged stock write-off','created_at':now,
      });
      final movementId = await txn.insert('stock_movements',{
        'document_id':documentId,'document_line_id':lineId,
        'product_id':productId,'direction':'OUT',
        'quantity_base':quantityBase,'created_by':approvedBy,'created_at':now,
      });
      var remaining = quantityBase;
      for (final batch in batches) {
        if (remaining <= 0.000001) break;
        final batchAvailable = (batch['available_base'] as num).toDouble();
        if (batchAvailable <= 0) continue;
        final take = batchAvailable < remaining ? batchAvailable : remaining;
        await txn.insert('stock_movement_allocations',{
          'stock_movement_id':movementId,'batch_id':batch['id'],
          'quantity_base':take,'entered_quantity':take,
          'unit_name_snapshot':baseUnit,'factor_to_base_snapshot':1.0,
        });
        remaining -= take;
      }
      await txn.insert('hr_inventory_condition_events',{
        'product_id':productId,'condition_type':'damaged',
        'quantity_base':quantityBase,'action':'write_off',
        'reason':reason.trim(),'approved_by':approvedBy,'approved_at':now,
        'created_by':approvedBy,'created_at':now,
      });
      await txn.insert('approval_history',{
        'document_id':documentId,'action':'approved','actor_id':approvedBy,
        'actor_name_snapshot':'User #$approvedBy','notes':'Damaged stock write-off',
        'created_at':now,
      });
      availableTotal -= quantityBase;
    });
  }

  Future<int> flagInventoryCondition({
    required int productId,
    int? batchId,
    required String conditionType,
    required double quantityBase,
    required String reason,
    required int createdBy,
  }) async {
    if (!['damaged','stagnant','expired','near_expiry','good'].contains(conditionType)) {
      throw ArgumentError('Invalid inventory condition');
    }
    if (quantityBase <= 0) throw ArgumentError('Quantity must be greater than zero');
    final db = await database;
    return db.transaction((txn) async {
      final stockRows = await txn.rawQuery('''
        SELECT COALESCE(SUM(CASE WHEN direction='IN' THEN quantity_base ELSE -quantity_base END),0) stock
        FROM stock_movements WHERE product_id=?
      ''',[productId]);
      final flaggedRows = await txn.rawQuery('''
        SELECT COALESCE(SUM(CASE WHEN action='flag' THEN quantity_base
          WHEN action IN ('write_off','restore') THEN -quantity_base ELSE 0 END),0) flagged
        FROM hr_inventory_condition_events WHERE product_id=? AND condition_type='damaged'
      ''',[productId]);
      final stock = (stockRows.first['stock'] as num).toDouble();
      final flagged = (flaggedRows.first['flagged'] as num).toDouble();
      if (quantityBase + flagged > stock + 0.000001) {
        throw StateError('Damaged quantity cannot exceed the unclassified stock balance');
      }
      final now = DateTime.now().toIso8601String();
      return txn.insert('hr_inventory_condition_events', {
        'product_id': productId,
        'batch_id': batchId,
        'condition_type': conditionType,
        'quantity_base': quantityBase,
        'action': 'flag',
        'reason': reason.trim(),
        'created_by': createdBy,
        'created_at': now,
      });
    });
  }
}
