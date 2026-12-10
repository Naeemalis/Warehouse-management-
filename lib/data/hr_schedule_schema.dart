import 'package:sqflite/sqflite.dart';
Future<void> createHrScheduleSchema(DatabaseExecutor db) async {
 await db.execute('''CREATE TABLE IF NOT EXISTS hr_work_assignments (
 id INTEGER PRIMARY KEY AUTOINCREMENT, employee_id INTEGER NOT NULL REFERENCES hr_employees(id) ON DELETE RESTRICT,
 work_location TEXT NOT NULL, work_start TEXT NOT NULL, work_end TEXT NOT NULL,
 work_days_json TEXT NOT NULL DEFAULT '[1,2,3,4,5,6]', effective_from TEXT NOT NULL, effective_to TEXT,
 created_by INTEGER, created_at TEXT NOT NULL, CHECK(work_end<>work_start))''');
 await db.execute('CREATE INDEX IF NOT EXISTS idx_hr_work_assignment_employee ON hr_work_assignments(employee_id,effective_from,effective_to)');
 await db.execute('''CREATE TABLE IF NOT EXISTS hr_attendance_approval_audit (
 id INTEGER PRIMARY KEY AUTOINCREMENT, attendance_event_id INTEGER NOT NULL REFERENCES hr_attendance_events(id) ON DELETE RESTRICT,
 employee_id INTEGER NOT NULL REFERENCES hr_employees(id) ON DELETE RESTRICT, action TEXT NOT NULL,
 reason TEXT NOT NULL, approved_by INTEGER NOT NULL, approved_at TEXT NOT NULL)''');
 final cols=await db.rawQuery('PRAGMA table_info(hr_attendance_events)');
 if(!cols.any((c)=>c['name']=='approved_by')) await db.execute('ALTER TABLE hr_attendance_events ADD COLUMN approved_by INTEGER');
 if(!cols.any((c)=>c['name']=='approved_at')) await db.execute('ALTER TABLE hr_attendance_events ADD COLUMN approved_at TEXT');
}