import 'dart:convert';
import 'wms_database.dart';
extension HrScheduleOperations on WmsDatabase {
 Future<void> saveHrWorkAssignment({required int employeeId,required String workLocation,required String workStart,required String workEnd,required List<int> workDays,required String effectiveFrom,required int createdBy}) async {
  final re=RegExp(r'^([01]\\d|2[0-3]):[0-5]\\d$');
  if(workLocation.trim().isEmpty||!re.hasMatch(workStart)||!re.hasMatch(workEnd)||workStart==workEnd||workDays.isEmpty||workDays.any((d)=>d<1||d>7)) throw ArgumentError('Enter valid work location, shift times and working days');
  final db=await database;
  await db.transaction((t) async {
   await t.update('hr_work_assignments',{'effective_to':effectiveFrom},where:'employee_id=? AND effective_to IS NULL AND effective_from<?',whereArgs:[employeeId,effectiveFrom]);
   await t.insert('hr_work_assignments',{'employee_id':employeeId,'work_location':workLocation.trim(),'work_start':workStart,'work_end':workEnd,'work_days_json':jsonEncode(workDays),'effective_from':effectiveFrom,'created_by':createdBy,'created_at':DateTime.now().toIso8601String()});
  });
 }
 Future<Map<String,Object?>?> hrCurrentWorkAssignment(int employeeId) async {
  final db=await database; final day=DateTime.now().toIso8601String().substring(0,10);
  final rows=await db.query('hr_work_assignments',where:'employee_id=? AND effective_from<=? AND (effective_to IS NULL OR effective_to>=?)',whereArgs:[employeeId,day,day],orderBy:'effective_from DESC,id DESC',limit:1);
  return rows.isEmpty?null:rows.first;
 }
 Future<void> updateHrEmployeeProfile({required int employeeId,required String employeeNo,required String fullName,required String phone,required String address,required String jobTitle,required int? departmentId,required String payType,required int baseSalaryMinor}) async {
  if(employeeNo.trim().isEmpty||fullName.trim().isEmpty||!['daily','monthly'].contains(payType)||baseSalaryMinor<0) throw ArgumentError('Invalid employee details');
  final db=await database; final n=await db.update('hr_employees',{'employee_no':employeeNo.trim(),'full_name':fullName.trim(),'phone':phone.trim(),'address':address.trim(),'job_title':jobTitle.trim(),'department_id':departmentId,'pay_type':payType,'base_salary_minor':baseSalaryMinor,'updated_at':DateTime.now().toIso8601String()},where:'id=? AND is_active=1',whereArgs:[employeeId]);
  if(n!=1) throw StateError('Active employee not found');
 }
 Future<void> deactivateHrEmployee(int employeeId) async {
  final db=await database; final n=await db.update('hr_employees',{'is_active':0,'updated_at':DateTime.now().toIso8601String()},where:'id=? AND is_active=1',whereArgs:[employeeId]); if(n!=1) throw StateError('Active employee not found');
 }
 Future<void> approveMissingHrCheckout({required int employeeId,required DateTime checkoutAt,required int approverId,required String reason}) async {
  if(reason.trim().isEmpty) throw ArgumentError('Approval reason is required');
  final db=await database;
  await db.transaction((t) async {
   final last=await t.query('hr_attendance_events',where:'employee_id=?',whereArgs:[employeeId],orderBy:'event_at DESC,id DESC',limit:1);
   if(last.isEmpty||last.first['event_type']!='check_in') throw StateError('No open attendance session');
   final start=DateTime.parse(last.first['event_at'] as String);
   if(checkoutAt.isBefore(start)||checkoutAt.isAfter(DateTime.now())) throw ArgumentError('Checkout must follow check-in and cannot be in the future');
   final now=DateTime.now().toIso8601String();
   final eventId=await t.insert('hr_attendance_events',{'employee_id':employeeId,'event_type':'check_out','event_at':checkoutAt.toIso8601String(),'device_key':'hr-admin','device_label':'HR manager approval','source':'admin_correction','signature_data':'[]','notes':reason.trim(),'approved_by':approverId,'approved_at':now,'created_at':now});
   await t.insert('hr_attendance_approval_audit',{'attendance_event_id':eventId,'employee_id':employeeId,'action':'approve_missing_checkout','reason':reason.trim(),'approved_by':approverId,'approved_at':now});
  });
 }
});
  if(workLocation.trim().isEmpty||!re.hasMatch(workStart)||!re.hasMatch(workEnd)||workStart==workEnd||workDays.isEmpty||workDays.any((d)=>d<1||d>7)) throw ArgumentError('Enter valid work location, shift times and working days');
  final db=await database;
  await db.transaction((t) async {
   await t.update('hr_work_assignments',{'effective_to':effectiveFrom},where:'employee_id=? AND effective_to IS NULL AND effective_from<?',whereArgs:[employeeId,effectiveFrom]);
   await t.insert('hr_work_assignments',{'employee_id':employeeId,'work_location':workLocation.trim(),'work_start':workStart,'work_end':workEnd,'work_days_json':jsonEncode(workDays),'effective_from':effectiveFrom,'created_by':createdBy,'created_at':DateTime.now().toIso8601String()});
  });
 }
 Future<Map<String,Object?>?> hrCurrentWorkAssignment(int employeeId) async {
  final db=await database; final day=DateTime.now().toIso8601String().substring(0,10);
  final rows=await db.query('hr_work_assignments',where:'employee_id=? AND effective_from<=? AND (effective_to IS NULL OR effective_to>=?)',whereArgs:[employeeId,day,day],orderBy:'effective_from DESC,id DESC',limit:1);
  return rows.isEmpty?null:rows.first;
 }
 Future<void> updateHrEmployeeProfile({required int employeeId,required String employeeNo,required String fullName,required String phone,required String address,required String jobTitle,required int? departmentId,required String payType,required int baseSalaryMinor}) async {
  if(employeeNo.trim().isEmpty||fullName.trim().isEmpty||!['daily','monthly'].contains(payType)||baseSalaryMinor<0) throw ArgumentError('Invalid employee details');
  final db=await database; final n=await db.update('hr_employees',{'employee_no':employeeNo.trim(),'full_name':fullName.trim(),'phone':phone.trim(),'address':address.trim(),'job_title':jobTitle.trim(),'department_id':departmentId,'pay_type':payType,'base_salary_minor':baseSalaryMinor,'updated_at':DateTime.now().toIso8601String()},where:'id=? AND is_active=1',whereArgs:[employeeId]);
  if(n!=1) throw StateError('Active employee not found');
 }
 Future<void> deactivateHrEmployee(int employeeId) async {
  final db=await database; final n=await db.update('hr_employees',{'is_active':0,'updated_at':DateTime.now().toIso8601String()},where:'id=? AND is_active=1',whereArgs:[employeeId]); if(n!=1) throw StateError('Active employee not found');
 }
 Future<void> approveMissingHrCheckout({required int employeeId,required DateTime checkoutAt,required int approverId,required String reason}) async {
  if(reason.trim().isEmpty) throw ArgumentError('Approval reason is required');
  final db=await database;
  await db.transaction((t) async {
   final last=await t.query('hr_attendance_events',where:'employee_id=?',whereArgs:[employeeId],orderBy:'event_at DESC,id DESC',limit:1);
   if(last.isEmpty||last.first['event_type']!='check_in') throw StateError('No open attendance session');
   final start=DateTime.parse(last.first['event_at'] as String);
   if(checkoutAt.isBefore(start)||checkoutAt.isAfter(DateTime.now())) throw ArgumentError('Checkout must follow check-in and cannot be in the future');
   final now=DateTime.now().toIso8601String();
   final eventId=await t.insert('hr_attendance_events',{'employee_id':employeeId,'event_type':'check_out','event_at':checkoutAt.toIso8601String(),'device_key':'hr-admin','device_label':'HR manager approval','source':'admin_correction','signature_data':'[]','notes':reason.trim(),'approved_by':approverId,'approved_at':now,'created_at':now});
   await t.insert('hr_attendance_approval_audit',{'attendance_event_id':eventId,'employee_id':employeeId,'action':'approve_missing_checkout','reason':reason.trim(),'approved_by':approverId,'approved_at':now});
  });
 }
}