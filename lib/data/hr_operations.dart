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
    if (!RegExp(r'^\d+.hasMatch(attendancePin)) throw ArgumentError('Attendance PIN must contain digits only');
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
    required String signatureData,
  }) async {
    if (!['check_in','check_out'].contains(eventType)) throw ArgumentError('Invalid attendance event');
    if (signatureData.trim().isEmpty || signatureData.trim() == '[]') {
      throw ArgumentError('Employee signature is required for attendance');
    }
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
        'signature_data': signatureData,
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


  Future<List<Map<String,Object?>>> hrPayrollPeriods() async {
    final db = await database;
    return db.rawQuery('''
      SELECT p.*,
        (SELECT COUNT(*) FROM hr_payroll_records r WHERE r.period_id=p.id) employee_count,
        (SELECT COALESCE(SUM(r.net_minor),0) FROM hr_payroll_records r WHERE r.period_id=p.id) net_total,
        (SELECT COALESCE(SUM(r.paid_minor),0) FROM hr_payroll_records r WHERE r.period_id=p.id) paid_total
      FROM hr_payroll_periods p ORDER BY p.period_start DESC,p.id DESC
    ''');
  }

  Future<List<Map<String,Object?>>> hrPayrollRecords(int periodId) async {
    final db = await database;
    return db.rawQuery('''
      SELECT r.*,e.employee_no,e.full_name,e.pay_type AS employee_pay_type
      FROM hr_payroll_records r JOIN hr_employees e ON e.id=r.employee_id
      WHERE r.period_id=? ORDER BY e.full_name COLLATE NOCASE
    ''',[periodId]);
  }

  Future<int> createHrAdvance({
    required int employeeId,
    required int amountMinor,
    required String reason,
    required int createdBy,
  }) async {
    if (amountMinor <= 0 || reason.trim().isEmpty) throw ArgumentError('A positive amount and reason are required');
    final db = await database;
    final now = DateTime.now().toIso8601String();
    return db.insert('hr_advances',{
      'employee_id':employeeId,'amount_minor':amountMinor,
      'advance_date':now.substring(0,10),'reason':reason.trim(),
      'status':'pending','created_by':createdBy,'created_at':now,
    });
  }

  Future<int> createHrLeave({
    required int employeeId,
    required String leaveType,
    required String startDate,
    required String endDate,
    required bool paid,
    required String reason,
    required int createdBy,
  }) async {
    if(endDate.compareTo(startDate)<0) throw ArgumentError('Leave end date precedes start date');
    final db=await database;
    return db.insert('hr_leaves',{
      'employee_id':employeeId,'leave_type':leaveType,
      'start_date':startDate,'end_date':endDate,
      'status':'pending','paid':paid?1:0,'reason':reason.trim(),
      'created_by':createdBy,'created_at':DateTime.now().toIso8601String(),
    });
  }

  Future<List<Map<String,Object?>>> pendingHrLeaves() async {
    final db=await database;
    return db.rawQuery("""
      SELECT l.*,e.full_name,e.employee_no FROM hr_leaves l
      JOIN hr_employees e ON e.id=l.employee_id
      WHERE l.status='pending' ORDER BY l.start_date,l.id
    """);
  }

  Future<void> decideHrLeave({required int leaveId,required int approverId,required bool approve}) async {
    final db=await database;
    final changed=await db.update('hr_leaves',{
      'status':approve?'approved':'rejected',
      'approved_by':approverId,'approved_at':DateTime.now().toIso8601String(),
    },where:"id=? AND status='pending'",whereArgs:[leaveId]);
    if(changed!=1) throw StateError('Leave request is no longer pending');
  }

  Future<int> createHrDisciplinaryAction({
    required int employeeId,
    required String actionType,
    required String reason,
    required String actionDate,
    int penaltyMinor=0,
    required int createdBy,
  }) async {
    if(!['warning','penalty','other'].contains(actionType) || reason.trim().isEmpty || penaltyMinor<0) throw ArgumentError('Invalid disciplinary action');
    if(actionType=='penalty' && penaltyMinor<=0) throw ArgumentError('A financial penalty must be greater than zero');
    final db=await database;
    final now=DateTime.now().toIso8601String();
    return db.insert('hr_disciplinary_actions',{
      'employee_id':employeeId,'action_type':actionType,'reason':reason.trim(),
      'action_date':actionDate,'penalty_minor':penaltyMinor,
      'status':'pending','created_by':createdBy,'created_at':now,
    });
  }

  Future<List<Map<String,Object?>>> pendingHrDisciplinaryActions() async {
    final db=await database;
    return db.rawQuery("""
      SELECT a.*,e.full_name,e.employee_no FROM hr_disciplinary_actions a
      JOIN hr_employees e ON e.id=a.employee_id
      WHERE a.status='pending' ORDER BY a.action_date,a.id
    """);
  }

  Future<void> decideHrDisciplinaryAction({required int actionId,required int approverId,required bool approve}) async {
    final db=await database;
    final changed=await db.update('hr_disciplinary_actions',{
      'status':approve?'approved':'rejected',
      'approved_by':approverId,'approved_at':DateTime.now().toIso8601String(),
    },where:"id=? AND status='pending'",whereArgs:[actionId]);
    if(changed!=1) throw StateError('Disciplinary action is no longer pending');
  }

  Future<int> addHrSalaryComponent({
    required int employeeId,
    required String componentType,
    required String label,
    required int amountMinor,
    required bool recurring,
  }) async {
    if(!['allowance','deduction'].contains(componentType) || label.trim().isEmpty || amountMinor<0) throw ArgumentError('Invalid salary component');
    final db=await database;
    return db.insert('hr_salary_components',{
      'employee_id':employeeId,'component_type':componentType,
      'label':label.trim(),'amount_minor':amountMinor,
      'recurring':recurring?1:0,'is_active':1,
      'created_at':DateTime.now().toIso8601String(),
    });
  }

  Future<List<Map<String,Object?>>> pendingHrAdvances() async {
    final db=await database;
    return db.rawQuery("""
      SELECT a.*,e.employee_no,e.full_name FROM hr_advances a
      JOIN hr_employees e ON e.id=a.employee_id
      WHERE a.status='pending' ORDER BY a.advance_date,a.id
    """);
  }

  Future<List<Map<String,Object?>>> hrEmployeeLedger(int employeeId) async {
    final db=await database;
    return db.query('hr_employee_ledger',where:'employee_id=?',whereArgs:[employeeId],orderBy:'created_at DESC,id DESC');
  }

  Future<void> approveHrAdvance({required int advanceId, required int approverId}) async {
    final db = await database;
    await db.transaction((txn) async {
      final rows = await txn.query('hr_advances',where:'id=?',whereArgs:[advanceId],limit:1);
      if(rows.isEmpty || rows.first['status']!='pending') throw StateError('Only pending employee advances can be approved');
      final advance=rows.first;
      final now=DateTime.now().toIso8601String();
      await txn.update('hr_advances',{'status':'approved','approved_by':approverId,'approved_at':now},where:'id=?',whereArgs:[advanceId]);
      await txn.insert('cashbox_transactions',{
        'transaction_type':'employee_advance','employee_id':advance['employee_id'],
        'amount_minor':advance['amount_minor'],'direction':'OUT',
        'description':'Employee advance: ${advance['reason']}',
        'created_by':approverId,'created_at':now,
      });
      final journalId=await txn.insert('accounting_journals',{
        'journal_no':'HR-ADVANCE-$advanceId','entry_date':now.substring(0,10),
        'source_type':'hr_employee_advance','source_id':advanceId,
        'description':'Employee advance to employee #${advance['employee_id']}',
        'status':'posted','created_by':approverId,'approved_by':approverId,
        'posted_at':now,'created_at':now,
      });
      await txn.insert('accounting_journal_lines',{
        'journal_id':journalId,'account_code':'1305','account_name_snapshot':'Employee advances receivable',
        'debit_minor':advance['amount_minor'],'credit_minor':0,'description':'Advance issued',
      });
      await txn.insert('accounting_journal_lines',{
        'journal_id':journalId,'account_code':'1000','account_name_snapshot':'Cash on hand',
        'debit_minor':0,'credit_minor':advance['amount_minor'],'description':'Cash advance paid',
      });
      await txn.insert('hr_employee_ledger',{
        'employee_id':advance['employee_id'],'entry_type':'advance_issued',
        'reference_table':'hr_advances','reference_id':advanceId,
        'debit_minor':advance['amount_minor'],'credit_minor':0,
        'description':'Approved employee advance: ${advance['reason']}',
        'created_by':approverId,'created_at':now,
      });
    });
  }

  Future<int> generateHrPayroll({
    required String periodStart,
    required String periodEnd,
    required int scheduledWorkdays,
    required int createdBy,
  }) async {
    if(periodEnd.compareTo(periodStart)<0 || scheduledWorkdays<=0) throw ArgumentError('Invalid payroll period or working days');
    final db=await database;
    return db.transaction((txn) async {
      final existing=await txn.query('hr_payroll_periods',where:'period_start=? AND period_end=?',whereArgs:[periodStart,periodEnd],limit:1);
      if(existing.isNotEmpty) throw StateError('A payroll period already exists for these dates');
      final now=DateTime.now().toIso8601String();
      final periodId=await txn.insert('hr_payroll_periods',{
        'period_start':periodStart,'period_end':periodEnd,'status':'draft',
        'created_by':createdBy,'created_at':now,
      });
      final employees=await txn.query('hr_employees',where:'is_active=1 AND hire_date<=?',whereArgs:[periodEnd]);
      for(final employee in employees){
        final employeeId=employee['id'] as int;
        final events=await txn.query('hr_attendance_events',
          columns:['event_type','event_at'],
          where:'employee_id=? AND event_at>=? AND event_at<?',
          whereArgs:[employeeId,'${periodStart}T00:00:00',DateTime.parse(periodEnd).add(const Duration(days:1)).toIso8601String()],
          orderBy:'event_at,id');
        final daily=<String,Set<String>>{};
        for(final event in events){
          final date=(event['event_at'] as String).substring(0,10);
          daily.putIfAbsent(date,()=> <String>{}).add(event['event_type'] as String);
        }
        final attended=daily.values.where((v)=>v.contains('check_in')&&v.contains('check_out')).length;
        final leaves=await txn.query('hr_leaves',
          where:"employee_id=? AND status='approved' AND paid=1 AND start_date<=? AND end_date>=?",
          whereArgs:[employeeId,periodEnd,periodStart]);
        var paidLeaveDays=0;
        for(final leave in leaves){
          final start=DateTime.parse(leave['start_date'] as String).isBefore(DateTime.parse(periodStart))?DateTime.parse(periodStart):DateTime.parse(leave['start_date'] as String);
          final end=DateTime.parse(leave['end_date'] as String).isAfter(DateTime.parse(periodEnd))?DateTime.parse(periodEnd):DateTime.parse(leave['end_date'] as String);
          paidLeaveDays+=end.difference(start).inDays+1;
        }
        final absenceDays=(scheduledWorkdays-attended-paidLeaveDays).clamp(0,scheduledWorkdays);
        final payType=employee['pay_type'] as String;
        final rate=employee['base_salary_minor'] as int;
        final paidDays=(attended+paidLeaveDays).clamp(0,scheduledWorkdays).toInt();
        final base=payType=='daily' ? rate*paidDays : rate;
        final absenceDeduction=payType=='monthly' ? ((rate/scheduledWorkdays)*absenceDays).round() : 0;
        final components=await txn.query('hr_salary_components',
          where:'employee_id=? AND is_active=1 AND (recurring=1 OR (created_at>=? AND created_at<?))',
          whereArgs:[employeeId,'${periodStart}T00:00:00',DateTime.parse(periodEnd).add(const Duration(days:1)).toIso8601String()]);
        var allowances=0,deductions=absenceDeduction;
        final items=<Map<String,Object?>>[];
        if(absenceDeduction>0) items.add({'item_type':'absence_deduction','description':'Absence deduction ($absenceDays days)','amount_minor':absenceDeduction,'source_table':null,'source_id':null});
        for(final component in components){
          final amount=component['amount_minor'] as int;
          if(component['component_type']=='allowance'){allowances+=amount;items.add({'item_type':'allowance','description':component['label'],'amount_minor':amount,'source_table':'hr_salary_components','source_id':component['id']});}
          else{deductions+=amount;items.add({'item_type':'deduction','description':component['label'],'amount_minor':amount,'source_table':'hr_salary_components','source_id':component['id']});}
        }
        final penalties=await txn.query('hr_disciplinary_actions',
          where:"employee_id=? AND status='approved' AND action_type='penalty' AND action_date>=? AND action_date<=?",
          whereArgs:[employeeId,periodStart,periodEnd]);
        for(final penalty in penalties){
          final amount=penalty['penalty_minor'] as int;
          deductions+=amount;
          items.add({'item_type':'disciplinary_penalty','description':penalty['reason'],'amount_minor':amount,'source_table':'hr_disciplinary_actions','source_id':penalty['id']});
        }
        final outstanding=await txn.rawQuery("SELECT COALESCE(SUM(amount_minor-deducted_minor),0) outstanding FROM hr_advances WHERE employee_id=? AND status='approved'",[employeeId]);
        final gross=base+allowances;
        // Payroll deductions cannot exceed gross earnings; any excess must be handled
        // through a separately approved recovery rather than creating negative pay.
        deductions=deductions.clamp(0,gross).toInt();
        final advanceAvailable=(outstanding.first['outstanding'] as num).toInt();
        final advances=(gross-deductions).clamp(0,advanceAvailable).toInt();
        final net=(gross-deductions-advances).clamp(0,1<<62).toInt();
        final recordId=await txn.insert('hr_payroll_records',{
          'period_id':periodId,'employee_id':employeeId,'pay_type':payType,
          'base_minor':base,'additions_minor':allowances,
          'deductions_minor':deductions,'advances_minor':advances,
          'net_minor':net,'paid_minor':0,'status':'draft',
          'calculation_snapshot':jsonEncode({'scheduled_workdays':scheduledWorkdays,'attended_days':attended,'paid_leave_days':paidLeaveDays,'absence_days':absenceDays}),
          'created_at':now,
        });
        for(final item in items){
          await txn.insert('hr_payroll_items',{...item,'payroll_record_id':recordId,'created_at':now});
        }
        if(advances>0){
          var remaining=advances;
          final advancesRows=await txn.query('hr_advances',where:"employee_id=? AND status='approved'",whereArgs:[employeeId],orderBy:'advance_date,id');
          for(final advance in advancesRows){
            if(remaining<=0)break;
            final outstandingAmount=(advance['amount_minor'] as int)-(advance['deducted_minor'] as int);
            if(outstandingAmount<=0)continue;
            final take=outstandingAmount<remaining?outstandingAmount:remaining;
            await txn.insert('hr_payroll_items',{
              'payroll_record_id':recordId,'item_type':'advance_deduction',
              'description':'Advance recovery #${advance['id']}',
              'amount_minor':take,'source_table':'hr_advances','source_id':advance['id'],'created_at':now,
            });
            remaining-=take;
          }
        }
      }
      return periodId;
    });
  }

  Future<void> approveHrPayrollPeriod({required int periodId, required int approverId}) async {
    final db=await database;
    await db.transaction((txn) async {
      final periods=await txn.query('hr_payroll_periods',where:'id=?',whereArgs:[periodId],limit:1);
      if(periods.isEmpty || periods.first['status']!='draft') throw StateError('Only draft payroll periods can be approved');
      final records=await txn.query('hr_payroll_records',where:'period_id=?',whereArgs:[periodId]);
      if(records.isEmpty) throw StateError('Payroll period has no employee records');
      final now=DateTime.now().toIso8601String();
      for(final record in records){
        final recordId=record['id'] as int;
        final items=await txn.query('hr_payroll_items',where:'payroll_record_id=?',whereArgs:[recordId]);
        final gross=(record['base_minor'] as int)+(record['additions_minor'] as int);
        final net=record['net_minor'] as int;
        final advances=record['advances_minor'] as int;
        final deductions=record['deductions_minor'] as int;
        final journalId=await txn.insert('accounting_journals',{
          'journal_no':'HR-PAY-${periodId}-${record['employee_id']}',
          'entry_date':now.substring(0,10),'source_type':'hr_payroll','source_id':recordId,
          'description':'Payroll accrual for employee #${record['employee_id']}',
          'status':'posted','created_by':approverId,'approved_by':approverId,
          'posted_at':now,'created_at':now,
        });
        if(gross>0) await txn.insert('accounting_journal_lines',{
          'journal_id':journalId,'account_code':'6100','account_name_snapshot':'Employee salary expense',
          'debit_minor':gross,'credit_minor':0,'description':'Gross payroll',
        });
        if(net>0) await txn.insert('accounting_journal_lines',{
          'journal_id':journalId,'account_code':'2100','account_name_snapshot':'Salaries payable',
          'debit_minor':0,'credit_minor':net,'description':'Net salary payable',
        });
        if(advances>0) await txn.insert('accounting_journal_lines',{
          'journal_id':journalId,'account_code':'1305','account_name_snapshot':'Employee advances receivable',
          'debit_minor':0,'credit_minor':advances,'description':'Recovery of employee advances',
        });
        if(deductions>0) await txn.insert('accounting_journal_lines',{
          'journal_id':journalId,'account_code':'4190','account_name_snapshot':'Payroll deductions and recoveries',
          'debit_minor':0,'credit_minor':deductions,'description':'Absence, penalties and other deductions',
        });
        final sumDebits=gross;
        final sumCredits=net+advances+deductions;
        if(sumDebits!=sumCredits) throw StateError('Payroll journal is not balanced for employee #${record['employee_id']}');
        await txn.update('hr_payroll_records',{'status':'approved'},where:'id=?',whereArgs:[recordId]);
        await txn.insert('hr_employee_ledger',{
          'employee_id':record['employee_id'],'entry_type':'salary_accrued',
          'reference_table':'hr_payroll_records','reference_id':recordId,
          'debit_minor':0,'credit_minor':net,'description':'Approved payroll period #$periodId',
          'created_by':approverId,'created_at':now,
        });
        for(final item in items.where((i)=>i['item_type']=='advance_deduction' && i['source_table']=='hr_advances')){
          final advanceId=item['source_id'] as int;
          final take=item['amount_minor'] as int;
          final advanceRows=await txn.query('hr_advances',where:'id=?',whereArgs:[advanceId],limit:1);
          if(advanceRows.isEmpty) throw StateError('Referenced employee advance no longer exists');
          final advance=advanceRows.first;
          final newDeducted=(advance['deducted_minor'] as int)+take;
          final total=advance['amount_minor'] as int;
          if(newDeducted>total) throw StateError('Employee advance would be deducted more than once');
          await txn.update('hr_advances',{
            'deducted_minor':newDeducted,'status':newDeducted==total?'deducted':'approved',
          },where:'id=?',whereArgs:[advanceId]);
          await txn.insert('hr_employee_ledger',{
            'employee_id':record['employee_id'],'entry_type':'advance_recovered',
            'reference_table':'hr_payroll_records','reference_id':recordId,
            'debit_minor':0,'credit_minor':take,
            'description':'Advance recovery #$advanceId',
            'created_by':approverId,'created_at':now,
          });
        }
      }
      await txn.update('hr_payroll_periods',{
        'status':'approved','approved_by':approverId,'approved_at':now,
      },where:'id=?',whereArgs:[periodId]);
    });
  }

  Future<int> payHrPayrollRecord({
    required int payrollRecordId,
    required int amountMinor,
    required int paidBy,
    String paymentMethod='cash',
    String? referenceNo,
  }) async {
    if(amountMinor<=0) throw ArgumentError('Payment must be positive');
    final db=await database;
    return db.transaction((txn) async {
      final rows=await txn.query('hr_payroll_records',where:'id=?',whereArgs:[payrollRecordId],limit:1);
      if(rows.isEmpty || !['approved','paid'].contains(rows.first['status'])) throw StateError('Payroll must be approved before payment');
      final record=rows.first;
      final due=(record['net_minor'] as int)-(record['paid_minor'] as int);
      if(amountMinor>due) throw StateError('Payment exceeds the remaining salary balance');
      final now=DateTime.now().toIso8601String();
      final paymentId=await txn.insert('hr_payroll_payments',{
        'payroll_record_id':payrollRecordId,'amount_minor':amountMinor,
        'paid_at':now,'payment_method':paymentMethod,'reference_no':referenceNo,
        'created_by':paidBy,'created_at':now,
      });
      final employeeId=record['employee_id'] as int;
      await txn.insert('cashbox_transactions',{
        'transaction_type':'salary_payment','employee_id':employeeId,
        'payroll_payment_id':paymentId,'amount_minor':amountMinor,'direction':'OUT',
        'description':'Salary payment for payroll record #$payrollRecordId',
        'created_by':paidBy,'created_at':now,
      });
      final journalId=await txn.insert('accounting_journals',{
        'journal_no':'HR-PAYMENT-$paymentId','entry_date':now.substring(0,10),
        'source_type':'hr_payroll_payment','source_id':paymentId,
        'description':'Salary payment for employee #$employeeId',
        'status':'posted','created_by':paidBy,'approved_by':paidBy,
        'posted_at':now,'created_at':now,
      });
      await txn.insert('accounting_journal_lines',{
        'journal_id':journalId,'account_code':'2100','account_name_snapshot':'Salaries payable',
        'debit_minor':amountMinor,'credit_minor':0,'description':'Settle salary payable',
      });
      await txn.insert('accounting_journal_lines',{
        'journal_id':journalId,'account_code':'1000','account_name_snapshot':'Cash on hand',
        'debit_minor':0,'credit_minor':amountMinor,'description':'Cash salary payment',
      });
      final paid=(record['paid_minor'] as int)+amountMinor;
      final status=paid==(record['net_minor'] as int)?'paid':'approved';
      await txn.update('hr_payroll_records',{'paid_minor':paid,'status':status},where:'id=?',whereArgs:[payrollRecordId]);
      await txn.insert('hr_employee_ledger',{
        'employee_id':employeeId,'entry_type':'salary_paid',
        'reference_table':'hr_payroll_payments','reference_id':paymentId,
        'debit_minor':amountMinor,'credit_minor':0,
        'description':'Salary payment',
        'created_by':paidBy,'created_at':now,
      });
      return paymentId;
    });
  }

  Future<void> closeHrPayrollPeriod({required int periodId, required int closedBy}) async {
    final db=await database;
    await db.transaction((txn) async {
      final rows=await txn.query('hr_payroll_periods',where:'id=?',whereArgs:[periodId],limit:1);
      if(rows.isEmpty || rows.first['status']!='approved') throw StateError('Only approved payroll periods can be closed');
      final unpaid=await txn.rawQuery("SELECT COUNT(*) c FROM hr_payroll_records WHERE period_id=? AND paid_minor<net_minor",[periodId]);
      if((unpaid.first['c'] as int)>0) throw StateError('Cannot close payroll while employee salaries remain unpaid');
      await txn.update('hr_payroll_periods',{'status':'closed'},where:'id=?',whereArgs:[periodId]);
    });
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
).hasMatch(attendancePin)) throw ArgumentError('Attendance PIN must contain digits only');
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
    required String signatureData,
  }) async {
    if (!['check_in','check_out'].contains(eventType)) throw ArgumentError('Invalid attendance event');
    if (signatureData.trim().isEmpty || signatureData.trim() == '[]') {
      throw ArgumentError('Employee signature is required for attendance');
    }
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
        'signature_data': signatureData,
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


  Future<List<Map<String,Object?>>> hrPayrollPeriods() async {
    final db = await database;
    return db.rawQuery('''
      SELECT p.*,
        (SELECT COUNT(*) FROM hr_payroll_records r WHERE r.period_id=p.id) employee_count,
        (SELECT COALESCE(SUM(r.net_minor),0) FROM hr_payroll_records r WHERE r.period_id=p.id) net_total,
        (SELECT COALESCE(SUM(r.paid_minor),0) FROM hr_payroll_records r WHERE r.period_id=p.id) paid_total
      FROM hr_payroll_periods p ORDER BY p.period_start DESC,p.id DESC
    ''');
  }

  Future<List<Map<String,Object?>>> hrPayrollRecords(int periodId) async {
    final db = await database;
    return db.rawQuery('''
      SELECT r.*,e.employee_no,e.full_name,e.pay_type AS employee_pay_type
      FROM hr_payroll_records r JOIN hr_employees e ON e.id=r.employee_id
      WHERE r.period_id=? ORDER BY e.full_name COLLATE NOCASE
    ''',[periodId]);
  }

  Future<int> createHrAdvance({
    required int employeeId,
    required int amountMinor,
    required String reason,
    required int createdBy,
  }) async {
    if (amountMinor <= 0 || reason.trim().isEmpty) throw ArgumentError('A positive amount and reason are required');
    final db = await database;
    final now = DateTime.now().toIso8601String();
    return db.insert('hr_advances',{
      'employee_id':employeeId,'amount_minor':amountMinor,
      'advance_date':now.substring(0,10),'reason':reason.trim(),
      'status':'pending','created_by':createdBy,'created_at':now,
    });
  }

  Future<int> createHrLeave({
    required int employeeId,
    required String leaveType,
    required String startDate,
    required String endDate,
    required bool paid,
    required String reason,
    required int createdBy,
  }) async {
    if(endDate.compareTo(startDate)<0) throw ArgumentError('Leave end date precedes start date');
    final db=await database;
    return db.insert('hr_leaves',{
      'employee_id':employeeId,'leave_type':leaveType,
      'start_date':startDate,'end_date':endDate,
      'status':'pending','paid':paid?1:0,'reason':reason.trim(),
      'created_by':createdBy,'created_at':DateTime.now().toIso8601String(),
    });
  }

  Future<List<Map<String,Object?>>> pendingHrLeaves() async {
    final db=await database;
    return db.rawQuery("""
      SELECT l.*,e.full_name,e.employee_no FROM hr_leaves l
      JOIN hr_employees e ON e.id=l.employee_id
      WHERE l.status='pending' ORDER BY l.start_date,l.id
    """);
  }

  Future<void> decideHrLeave({required int leaveId,required int approverId,required bool approve}) async {
    final db=await database;
    final changed=await db.update('hr_leaves',{
      'status':approve?'approved':'rejected',
      'approved_by':approverId,'approved_at':DateTime.now().toIso8601String(),
    },where:"id=? AND status='pending'",whereArgs:[leaveId]);
    if(changed!=1) throw StateError('Leave request is no longer pending');
  }

  Future<int> createHrDisciplinaryAction({
    required int employeeId,
    required String actionType,
    required String reason,
    required String actionDate,
    int penaltyMinor=0,
    required int createdBy,
  }) async {
    if(!['warning','penalty','other'].contains(actionType) || reason.trim().isEmpty || penaltyMinor<0) throw ArgumentError('Invalid disciplinary action');
    if(actionType=='penalty' && penaltyMinor<=0) throw ArgumentError('A financial penalty must be greater than zero');
    final db=await database;
    final now=DateTime.now().toIso8601String();
    return db.insert('hr_disciplinary_actions',{
      'employee_id':employeeId,'action_type':actionType,'reason':reason.trim(),
      'action_date':actionDate,'penalty_minor':penaltyMinor,
      'status':'pending','created_by':createdBy,'created_at':now,
    });
  }

  Future<List<Map<String,Object?>>> pendingHrDisciplinaryActions() async {
    final db=await database;
    return db.rawQuery("""
      SELECT a.*,e.full_name,e.employee_no FROM hr_disciplinary_actions a
      JOIN hr_employees e ON e.id=a.employee_id
      WHERE a.status='pending' ORDER BY a.action_date,a.id
    """);
  }

  Future<void> decideHrDisciplinaryAction({required int actionId,required int approverId,required bool approve}) async {
    final db=await database;
    final changed=await db.update('hr_disciplinary_actions',{
      'status':approve?'approved':'rejected',
      'approved_by':approverId,'approved_at':DateTime.now().toIso8601String(),
    },where:"id=? AND status='pending'",whereArgs:[actionId]);
    if(changed!=1) throw StateError('Disciplinary action is no longer pending');
  }

  Future<int> addHrSalaryComponent({
    required int employeeId,
    required String componentType,
    required String label,
    required int amountMinor,
    required bool recurring,
  }) async {
    if(!['allowance','deduction'].contains(componentType) || label.trim().isEmpty || amountMinor<0) throw ArgumentError('Invalid salary component');
    final db=await database;
    return db.insert('hr_salary_components',{
      'employee_id':employeeId,'component_type':componentType,
      'label':label.trim(),'amount_minor':amountMinor,
      'recurring':recurring?1:0,'is_active':1,
      'created_at':DateTime.now().toIso8601String(),
    });
  }

  Future<List<Map<String,Object?>>> pendingHrAdvances() async {
    final db=await database;
    return db.rawQuery("""
      SELECT a.*,e.employee_no,e.full_name FROM hr_advances a
      JOIN hr_employees e ON e.id=a.employee_id
      WHERE a.status='pending' ORDER BY a.advance_date,a.id
    """);
  }

  Future<List<Map<String,Object?>>> hrEmployeeLedger(int employeeId) async {
    final db=await database;
    return db.query('hr_employee_ledger',where:'employee_id=?',whereArgs:[employeeId],orderBy:'created_at DESC,id DESC');
  }

  Future<void> approveHrAdvance({required int advanceId, required int approverId}) async {
    final db = await database;
    await db.transaction((txn) async {
      final rows = await txn.query('hr_advances',where:'id=?',whereArgs:[advanceId],limit:1);
      if(rows.isEmpty || rows.first['status']!='pending') throw StateError('Only pending employee advances can be approved');
      final advance=rows.first;
      final now=DateTime.now().toIso8601String();
      await txn.update('hr_advances',{'status':'approved','approved_by':approverId,'approved_at':now},where:'id=?',whereArgs:[advanceId]);
      await txn.insert('cashbox_transactions',{
        'transaction_type':'employee_advance','employee_id':advance['employee_id'],
        'amount_minor':advance['amount_minor'],'direction':'OUT',
        'description':'Employee advance: ${advance['reason']}',
        'created_by':approverId,'created_at':now,
      });
      final journalId=await txn.insert('accounting_journals',{
        'journal_no':'HR-ADVANCE-$advanceId','entry_date':now.substring(0,10),
        'source_type':'hr_employee_advance','source_id':advanceId,
        'description':'Employee advance to employee #${advance['employee_id']}',
        'status':'posted','created_by':approverId,'approved_by':approverId,
        'posted_at':now,'created_at':now,
      });
      await txn.insert('accounting_journal_lines',{
        'journal_id':journalId,'account_code':'1305','account_name_snapshot':'Employee advances receivable',
        'debit_minor':advance['amount_minor'],'credit_minor':0,'description':'Advance issued',
      });
      await txn.insert('accounting_journal_lines',{
        'journal_id':journalId,'account_code':'1000','account_name_snapshot':'Cash on hand',
        'debit_minor':0,'credit_minor':advance['amount_minor'],'description':'Cash advance paid',
      });
      await txn.insert('hr_employee_ledger',{
        'employee_id':advance['employee_id'],'entry_type':'advance_issued',
        'reference_table':'hr_advances','reference_id':advanceId,
        'debit_minor':advance['amount_minor'],'credit_minor':0,
        'description':'Approved employee advance: ${advance['reason']}',
        'created_by':approverId,'created_at':now,
      });
    });
  }

  Future<int> generateHrPayroll({
    required String periodStart,
    required String periodEnd,
    required int scheduledWorkdays,
    required int createdBy,
  }) async {
    if(periodEnd.compareTo(periodStart)<0 || scheduledWorkdays<=0) throw ArgumentError('Invalid payroll period or working days');
    final db=await database;
    return db.transaction((txn) async {
      final existing=await txn.query('hr_payroll_periods',where:'period_start=? AND period_end=?',whereArgs:[periodStart,periodEnd],limit:1);
      if(existing.isNotEmpty) throw StateError('A payroll period already exists for these dates');
      final now=DateTime.now().toIso8601String();
      final periodId=await txn.insert('hr_payroll_periods',{
        'period_start':periodStart,'period_end':periodEnd,'status':'draft',
        'created_by':createdBy,'created_at':now,
      });
      final employees=await txn.query('hr_employees',where:'is_active=1 AND hire_date<=?',whereArgs:[periodEnd]);
      for(final employee in employees){
        final employeeId=employee['id'] as int;
        final events=await txn.query('hr_attendance_events',
          columns:['event_type','event_at'],
          where:'employee_id=? AND event_at>=? AND event_at<?',
          whereArgs:[employeeId,'${periodStart}T00:00:00',DateTime.parse(periodEnd).add(const Duration(days:1)).toIso8601String()],
          orderBy:'event_at,id');
        final daily=<String,Set<String>>{};
        for(final event in events){
          final date=(event['event_at'] as String).substring(0,10);
          daily.putIfAbsent(date,()=> <String>{}).add(event['event_type'] as String);
        }
        final attended=daily.values.where((v)=>v.contains('check_in')&&v.contains('check_out')).length;
        final leaves=await txn.query('hr_leaves',
          where:"employee_id=? AND status='approved' AND paid=1 AND start_date<=? AND end_date>=?",
          whereArgs:[employeeId,periodEnd,periodStart]);
        var paidLeaveDays=0;
        for(final leave in leaves){
          final start=DateTime.parse(leave['start_date'] as String).isBefore(DateTime.parse(periodStart))?DateTime.parse(periodStart):DateTime.parse(leave['start_date'] as String);
          final end=DateTime.parse(leave['end_date'] as String).isAfter(DateTime.parse(periodEnd))?DateTime.parse(periodEnd):DateTime.parse(leave['end_date'] as String);
          paidLeaveDays+=end.difference(start).inDays+1;
        }
        final absenceDays=(scheduledWorkdays-attended-paidLeaveDays).clamp(0,scheduledWorkdays);
        final payType=employee['pay_type'] as String;
        final rate=employee['base_salary_minor'] as int;
        final paidDays=(attended+paidLeaveDays).clamp(0,scheduledWorkdays).toInt();
        final base=payType=='daily' ? rate*paidDays : rate;
        final absenceDeduction=payType=='monthly' ? ((rate/scheduledWorkdays)*absenceDays).round() : 0;
        final components=await txn.query('hr_salary_components',
          where:'employee_id=? AND is_active=1 AND (recurring=1 OR (created_at>=? AND created_at<?))',
          whereArgs:[employeeId,'${periodStart}T00:00:00',DateTime.parse(periodEnd).add(const Duration(days:1)).toIso8601String()]);
        var allowances=0,deductions=absenceDeduction;
        final items=<Map<String,Object?>>[];
        if(absenceDeduction>0) items.add({'item_type':'absence_deduction','description':'Absence deduction ($absenceDays days)','amount_minor':absenceDeduction,'source_table':null,'source_id':null});
        for(final component in components){
          final amount=component['amount_minor'] as int;
          if(component['component_type']=='allowance'){allowances+=amount;items.add({'item_type':'allowance','description':component['label'],'amount_minor':amount,'source_table':'hr_salary_components','source_id':component['id']});}
          else{deductions+=amount;items.add({'item_type':'deduction','description':component['label'],'amount_minor':amount,'source_table':'hr_salary_components','source_id':component['id']});}
        }
        final penalties=await txn.query('hr_disciplinary_actions',
          where:"employee_id=? AND status='approved' AND action_type='penalty' AND action_date>=? AND action_date<=?",
          whereArgs:[employeeId,periodStart,periodEnd]);
        for(final penalty in penalties){
          final amount=penalty['penalty_minor'] as int;
          deductions+=amount;
          items.add({'item_type':'disciplinary_penalty','description':penalty['reason'],'amount_minor':amount,'source_table':'hr_disciplinary_actions','source_id':penalty['id']});
        }
        final outstanding=await txn.rawQuery("SELECT COALESCE(SUM(amount_minor-deducted_minor),0) outstanding FROM hr_advances WHERE employee_id=? AND status='approved'",[employeeId]);
        final gross=base+allowances;
        // Payroll deductions cannot exceed gross earnings; any excess must be handled
        // through a separately approved recovery rather than creating negative pay.
        deductions=deductions.clamp(0,gross).toInt();
        final advanceAvailable=(outstanding.first['outstanding'] as num).toInt();
        final advances=(gross-deductions).clamp(0,advanceAvailable).toInt();
        final net=(gross-deductions-advances).clamp(0,1<<62).toInt();
        final recordId=await txn.insert('hr_payroll_records',{
          'period_id':periodId,'employee_id':employeeId,'pay_type':payType,
          'base_minor':base,'additions_minor':allowances,
          'deductions_minor':deductions,'advances_minor':advances,
          'net_minor':net,'paid_minor':0,'status':'draft',
          'calculation_snapshot':jsonEncode({'scheduled_workdays':scheduledWorkdays,'attended_days':attended,'paid_leave_days':paidLeaveDays,'absence_days':absenceDays}),
          'created_at':now,
        });
        for(final item in items){
          await txn.insert('hr_payroll_items',{...item,'payroll_record_id':recordId,'created_at':now});
        }
        if(advances>0){
          var remaining=advances;
          final advancesRows=await txn.query('hr_advances',where:"employee_id=? AND status='approved'",whereArgs:[employeeId],orderBy:'advance_date,id');
          for(final advance in advancesRows){
            if(remaining<=0)break;
            final outstandingAmount=(advance['amount_minor'] as int)-(advance['deducted_minor'] as int);
            if(outstandingAmount<=0)continue;
            final take=outstandingAmount<remaining?outstandingAmount:remaining;
            await txn.insert('hr_payroll_items',{
              'payroll_record_id':recordId,'item_type':'advance_deduction',
              'description':'Advance recovery #${advance['id']}',
              'amount_minor':take,'source_table':'hr_advances','source_id':advance['id'],'created_at':now,
            });
            remaining-=take;
          }
        }
      }
      return periodId;
    });
  }

  Future<void> approveHrPayrollPeriod({required int periodId, required int approverId}) async {
    final db=await database;
    await db.transaction((txn) async {
      final periods=await txn.query('hr_payroll_periods',where:'id=?',whereArgs:[periodId],limit:1);
      if(periods.isEmpty || periods.first['status']!='draft') throw StateError('Only draft payroll periods can be approved');
      final records=await txn.query('hr_payroll_records',where:'period_id=?',whereArgs:[periodId]);
      if(records.isEmpty) throw StateError('Payroll period has no employee records');
      final now=DateTime.now().toIso8601String();
      for(final record in records){
        final recordId=record['id'] as int;
        final items=await txn.query('hr_payroll_items',where:'payroll_record_id=?',whereArgs:[recordId]);
        final gross=(record['base_minor'] as int)+(record['additions_minor'] as int);
        final net=record['net_minor'] as int;
        final advances=record['advances_minor'] as int;
        final deductions=record['deductions_minor'] as int;
        final journalId=await txn.insert('accounting_journals',{
          'journal_no':'HR-PAY-${periodId}-${record['employee_id']}',
          'entry_date':now.substring(0,10),'source_type':'hr_payroll','source_id':recordId,
          'description':'Payroll accrual for employee #${record['employee_id']}',
          'status':'posted','created_by':approverId,'approved_by':approverId,
          'posted_at':now,'created_at':now,
        });
        if(gross>0) await txn.insert('accounting_journal_lines',{
          'journal_id':journalId,'account_code':'6100','account_name_snapshot':'Employee salary expense',
          'debit_minor':gross,'credit_minor':0,'description':'Gross payroll',
        });
        if(net>0) await txn.insert('accounting_journal_lines',{
          'journal_id':journalId,'account_code':'2100','account_name_snapshot':'Salaries payable',
          'debit_minor':0,'credit_minor':net,'description':'Net salary payable',
        });
        if(advances>0) await txn.insert('accounting_journal_lines',{
          'journal_id':journalId,'account_code':'1305','account_name_snapshot':'Employee advances receivable',
          'debit_minor':0,'credit_minor':advances,'description':'Recovery of employee advances',
        });
        if(deductions>0) await txn.insert('accounting_journal_lines',{
          'journal_id':journalId,'account_code':'4190','account_name_snapshot':'Payroll deductions and recoveries',
          'debit_minor':0,'credit_minor':deductions,'description':'Absence, penalties and other deductions',
        });
        final sumDebits=gross;
        final sumCredits=net+advances+deductions;
        if(sumDebits!=sumCredits) throw StateError('Payroll journal is not balanced for employee #${record['employee_id']}');
        await txn.update('hr_payroll_records',{'status':'approved'},where:'id=?',whereArgs:[recordId]);
        await txn.insert('hr_employee_ledger',{
          'employee_id':record['employee_id'],'entry_type':'salary_accrued',
          'reference_table':'hr_payroll_records','reference_id':recordId,
          'debit_minor':0,'credit_minor':net,'description':'Approved payroll period #$periodId',
          'created_by':approverId,'created_at':now,
        });
        for(final item in items.where((i)=>i['item_type']=='advance_deduction' && i['source_table']=='hr_advances')){
          final advanceId=item['source_id'] as int;
          final take=item['amount_minor'] as int;
          final advanceRows=await txn.query('hr_advances',where:'id=?',whereArgs:[advanceId],limit:1);
          if(advanceRows.isEmpty) throw StateError('Referenced employee advance no longer exists');
          final advance=advanceRows.first;
          final newDeducted=(advance['deducted_minor'] as int)+take;
          final total=advance['amount_minor'] as int;
          if(newDeducted>total) throw StateError('Employee advance would be deducted more than once');
          await txn.update('hr_advances',{
            'deducted_minor':newDeducted,'status':newDeducted==total?'deducted':'approved',
          },where:'id=?',whereArgs:[advanceId]);
          await txn.insert('hr_employee_ledger',{
            'employee_id':record['employee_id'],'entry_type':'advance_recovered',
            'reference_table':'hr_payroll_records','reference_id':recordId,
            'debit_minor':0,'credit_minor':take,
            'description':'Advance recovery #$advanceId',
            'created_by':approverId,'created_at':now,
          });
        }
      }
      await txn.update('hr_payroll_periods',{
        'status':'approved','approved_by':approverId,'approved_at':now,
      },where:'id=?',whereArgs:[periodId]);
    });
  }

  Future<int> payHrPayrollRecord({
    required int payrollRecordId,
    required int amountMinor,
    required int paidBy,
    String paymentMethod='cash',
    String? referenceNo,
  }) async {
    if(amountMinor<=0) throw ArgumentError('Payment must be positive');
    final db=await database;
    return db.transaction((txn) async {
      final rows=await txn.query('hr_payroll_records',where:'id=?',whereArgs:[payrollRecordId],limit:1);
      if(rows.isEmpty || !['approved','paid'].contains(rows.first['status'])) throw StateError('Payroll must be approved before payment');
      final record=rows.first;
      final due=(record['net_minor'] as int)-(record['paid_minor'] as int);
      if(amountMinor>due) throw StateError('Payment exceeds the remaining salary balance');
      final now=DateTime.now().toIso8601String();
      final paymentId=await txn.insert('hr_payroll_payments',{
        'payroll_record_id':payrollRecordId,'amount_minor':amountMinor,
        'paid_at':now,'payment_method':paymentMethod,'reference_no':referenceNo,
        'created_by':paidBy,'created_at':now,
      });
      final employeeId=record['employee_id'] as int;
      await txn.insert('cashbox_transactions',{
        'transaction_type':'salary_payment','employee_id':employeeId,
        'payroll_payment_id':paymentId,'amount_minor':amountMinor,'direction':'OUT',
        'description':'Salary payment for payroll record #$payrollRecordId',
        'created_by':paidBy,'created_at':now,
      });
      final journalId=await txn.insert('accounting_journals',{
        'journal_no':'HR-PAYMENT-$paymentId','entry_date':now.substring(0,10),
        'source_type':'hr_payroll_payment','source_id':paymentId,
        'description':'Salary payment for employee #$employeeId',
        'status':'posted','created_by':paidBy,'approved_by':paidBy,
        'posted_at':now,'created_at':now,
      });
      await txn.insert('accounting_journal_lines',{
        'journal_id':journalId,'account_code':'2100','account_name_snapshot':'Salaries payable',
        'debit_minor':amountMinor,'credit_minor':0,'description':'Settle salary payable',
      });
      await txn.insert('accounting_journal_lines',{
        'journal_id':journalId,'account_code':'1000','account_name_snapshot':'Cash on hand',
        'debit_minor':0,'credit_minor':amountMinor,'description':'Cash salary payment',
      });
      final paid=(record['paid_minor'] as int)+amountMinor;
      final status=paid==(record['net_minor'] as int)?'paid':'approved';
      await txn.update('hr_payroll_records',{'paid_minor':paid,'status':status},where:'id=?',whereArgs:[payrollRecordId]);
      await txn.insert('hr_employee_ledger',{
        'employee_id':employeeId,'entry_type':'salary_paid',
        'reference_table':'hr_payroll_payments','reference_id':paymentId,
        'debit_minor':amountMinor,'credit_minor':0,
        'description':'Salary payment',
        'created_by':paidBy,'created_at':now,
      });
      return paymentId;
    });
  }

  Future<void> closeHrPayrollPeriod({required int periodId, required int closedBy}) async {
    final db=await database;
    await db.transaction((txn) async {
      final rows=await txn.query('hr_payroll_periods',where:'id=?',whereArgs:[periodId],limit:1);
      if(rows.isEmpty || rows.first['status']!='approved') throw StateError('Only approved payroll periods can be closed');
      final unpaid=await txn.rawQuery("SELECT COUNT(*) c FROM hr_payroll_records WHERE period_id=? AND paid_minor<net_minor",[periodId]);
      if((unpaid.first['c'] as int)>0) throw StateError('Cannot close payroll while employee salaries remain unpaid');
      await txn.update('hr_payroll_periods',{'status':'closed'},where:'id=?',whereArgs:[periodId]);
    });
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
