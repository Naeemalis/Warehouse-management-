import 'package:sqflite/sqflite.dart';

/// Local-first HR and cash-control schema. All monetary values use the
/// application's canonical thousandths scale (x1000).
Future<void> createHrSchema(DatabaseExecutor db) async {
  await db.insert('permissions', {'permission_key':'hr.manage','label_ar':'إدارة الموظفين والموارد البشرية','module':'الموارد البشرية'}, conflictAlgorithm: ConflictAlgorithm.ignore);
  await db.insert('permissions', {'permission_key':'cashbox.manage','label_ar':'إدارة الصندوق والتقارير المالية','module':'الصندوق'}, conflictAlgorithm: ConflictAlgorithm.ignore);
  await db.execute('''CREATE TABLE IF NOT EXISTS hr_employees (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    employee_no TEXT NOT NULL UNIQUE,
    full_name TEXT NOT NULL,
    phone TEXT,
    address TEXT,
    job_title TEXT,
    department_id INTEGER REFERENCES departments(id) ON DELETE SET NULL,
    hire_date TEXT NOT NULL,
    pay_type TEXT NOT NULL CHECK(pay_type IN ('monthly','daily')),
    base_salary_minor INTEGER NOT NULL DEFAULT 0 CHECK(base_salary_minor >= 0),
    attendance_pin_hash TEXT NOT NULL,
    attendance_pin_salt TEXT NOT NULL,
    is_active INTEGER NOT NULL DEFAULT 1 CHECK(is_active IN (0,1)),
    linked_user_id INTEGER REFERENCES users(id) ON DELETE SET NULL,
    notes TEXT,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
  )''');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_hr_employees_active ON hr_employees(is_active, full_name)');
  await db.execute('''CREATE TABLE IF NOT EXISTS hr_device_registry (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    device_key TEXT NOT NULL UNIQUE,
    device_label TEXT NOT NULL,
    is_approved INTEGER NOT NULL DEFAULT 0 CHECK(is_approved IN (0,1)),
    approved_by INTEGER,
    approved_at TEXT,
    created_at TEXT NOT NULL
  )''');
  await db.execute('''CREATE TABLE IF NOT EXISTS hr_attendance_events (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    employee_id INTEGER NOT NULL REFERENCES hr_employees(id) ON DELETE RESTRICT,
    event_type TEXT NOT NULL CHECK(event_type IN ('check_in','check_out')),
    event_at TEXT NOT NULL,
    device_key TEXT NOT NULL,
    device_label TEXT,
    source TEXT NOT NULL DEFAULT 'employee_device' CHECK(source IN ('employee_device','admin_correction')),
    signature_data TEXT NOT NULL DEFAULT '[]',
    notes TEXT,
    created_at TEXT NOT NULL
  )''');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_hr_attendance_employee_time ON hr_attendance_events(employee_id, event_at)');
  await db.execute('''CREATE TABLE IF NOT EXISTS hr_leaves (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    employee_id INTEGER NOT NULL REFERENCES hr_employees(id) ON DELETE RESTRICT,
    leave_type TEXT NOT NULL,
    start_date TEXT NOT NULL,
    end_date TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'pending' CHECK(status IN ('pending','approved','rejected','cancelled')),
    paid INTEGER NOT NULL DEFAULT 1 CHECK(paid IN (0,1)),
    reason TEXT,
    approved_by INTEGER,
    approved_at TEXT,
    created_by INTEGER,
    created_at TEXT NOT NULL,
    CHECK(end_date >= start_date)
  )''');
  await db.execute('''CREATE TABLE IF NOT EXISTS hr_disciplinary_actions (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    employee_id INTEGER NOT NULL REFERENCES hr_employees(id) ON DELETE RESTRICT,
    action_type TEXT NOT NULL CHECK(action_type IN ('warning','penalty','other')),
    reason TEXT NOT NULL,
    action_date TEXT NOT NULL,
    penalty_minor INTEGER NOT NULL DEFAULT 0 CHECK(penalty_minor >= 0),
    status TEXT NOT NULL DEFAULT 'pending' CHECK(status IN ('pending','approved','rejected','cancelled')),
    approved_by INTEGER,
    approved_at TEXT,
    created_by INTEGER,
    created_at TEXT NOT NULL
  )''');
  await db.execute('''CREATE TABLE IF NOT EXISTS hr_salary_components (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    employee_id INTEGER NOT NULL REFERENCES hr_employees(id) ON DELETE RESTRICT,
    component_type TEXT NOT NULL CHECK(component_type IN ('allowance','deduction')),
    label TEXT NOT NULL,
    amount_minor INTEGER NOT NULL CHECK(amount_minor >= 0),
    recurring INTEGER NOT NULL DEFAULT 0 CHECK(recurring IN (0,1)),
    is_active INTEGER NOT NULL DEFAULT 1 CHECK(is_active IN (0,1)),
    created_at TEXT NOT NULL
  )''');
  await db.execute('''CREATE TABLE IF NOT EXISTS hr_advances (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    employee_id INTEGER NOT NULL REFERENCES hr_employees(id) ON DELETE RESTRICT,
    amount_minor INTEGER NOT NULL CHECK(amount_minor > 0),
    advance_date TEXT NOT NULL,
    reason TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'pending' CHECK(status IN ('pending','approved','rejected','deducted','cancelled')),
    approved_by INTEGER,
    approved_at TEXT,
    deducted_minor INTEGER NOT NULL DEFAULT 0 CHECK(deducted_minor >= 0),
    installment_minor INTEGER NOT NULL DEFAULT 0 CHECK(installment_minor >= 0),
    created_by INTEGER,
    created_at TEXT NOT NULL
  )''');
  await db.execute('''CREATE TABLE IF NOT EXISTS hr_payroll_periods (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    period_start TEXT NOT NULL,
    period_end TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'draft' CHECK(status IN ('draft','approved','closed')),
    created_by INTEGER,
    approved_by INTEGER,
    approved_at TEXT,
    created_at TEXT NOT NULL,
    UNIQUE(period_start, period_end),
    CHECK(period_end >= period_start)
  )''');
  await db.execute('''CREATE TABLE IF NOT EXISTS hr_payroll_records (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    period_id INTEGER NOT NULL REFERENCES hr_payroll_periods(id) ON DELETE RESTRICT,
    employee_id INTEGER NOT NULL REFERENCES hr_employees(id) ON DELETE RESTRICT,
    pay_type TEXT NOT NULL CHECK(pay_type IN ('monthly','daily')),
    base_minor INTEGER NOT NULL DEFAULT 0,
    additions_minor INTEGER NOT NULL DEFAULT 0,
    deductions_minor INTEGER NOT NULL DEFAULT 0,
    advances_minor INTEGER NOT NULL DEFAULT 0,
    net_minor INTEGER NOT NULL DEFAULT 0,
    paid_minor INTEGER NOT NULL DEFAULT 0,
    status TEXT NOT NULL DEFAULT 'draft' CHECK(status IN ('draft','approved','paid','adjusted')),
    calculation_snapshot TEXT,
    created_at TEXT NOT NULL,
    UNIQUE(period_id, employee_id)
  )''');
  await db.execute('''CREATE TABLE IF NOT EXISTS hr_payroll_items (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    payroll_record_id INTEGER NOT NULL REFERENCES hr_payroll_records(id) ON DELETE RESTRICT,
    item_type TEXT NOT NULL,
    description TEXT NOT NULL,
    amount_minor INTEGER NOT NULL,
    source_table TEXT,
    source_id INTEGER,
    created_at TEXT NOT NULL
  )''');
  await db.execute('''CREATE TABLE IF NOT EXISTS hr_payroll_payments (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    payroll_record_id INTEGER NOT NULL REFERENCES hr_payroll_records(id) ON DELETE RESTRICT,
    amount_minor INTEGER NOT NULL CHECK(amount_minor > 0),
    paid_at TEXT NOT NULL,
    payment_method TEXT NOT NULL DEFAULT 'cash',
    reference_no TEXT,
    created_by INTEGER,
    created_at TEXT NOT NULL
  )''');
  await db.execute('''CREATE TABLE IF NOT EXISTS hr_employee_ledger (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    employee_id INTEGER NOT NULL REFERENCES hr_employees(id) ON DELETE RESTRICT,
    entry_type TEXT NOT NULL,
    reference_table TEXT,
    reference_id INTEGER,
    debit_minor INTEGER NOT NULL DEFAULT 0,
    credit_minor INTEGER NOT NULL DEFAULT 0,
    description TEXT NOT NULL,
    created_by INTEGER,
    created_at TEXT NOT NULL
  )''');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_hr_employee_ledger ON hr_employee_ledger(employee_id, created_at)');
  await db.execute('''CREATE TABLE IF NOT EXISTS cashbox_transactions (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    transaction_type TEXT NOT NULL CHECK(transaction_type IN ('salary_payment','employee_advance','expense_recovery','supplier_payment','customer_receipt','operating_expense','purchase_payment','reversal','other')),
    employee_id INTEGER REFERENCES hr_employees(id) ON DELETE RESTRICT,
    payroll_payment_id INTEGER REFERENCES hr_payroll_payments(id) ON DELETE RESTRICT,
    amount_minor INTEGER NOT NULL CHECK(amount_minor > 0),
    direction TEXT NOT NULL CHECK(direction IN ('IN','OUT')),
    description TEXT NOT NULL,
    created_by INTEGER,
    created_at TEXT NOT NULL
  )''');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_cashbox_date ON cashbox_transactions(created_at, direction)');
  // Cash customer receipts and supplier settlements flow into the cashbox exactly once.
  // Non-cash methods remain in party statements but do not change physical cash.
  await db.execute("""
    CREATE TRIGGER IF NOT EXISTS trg_customer_payment_cashbox_insert
    AFTER INSERT ON customer_payments
    WHEN lower(COALESCE(NEW.payment_method,'cash'))='cash'
    BEGIN
      INSERT INTO cashbox_transactions(
        transaction_type,amount_minor,direction,description,created_by,created_at
      ) VALUES(
        'customer_receipt',NEW.amount_minor,'IN',
        'Customer payment #' || NEW.id,NEW.created_by,COALESCE(NEW.created_at,NEW.payment_date)
      );
    END;
  """);
  await db.execute("""
    CREATE TRIGGER IF NOT EXISTS trg_supplier_payment_cashbox_insert
    AFTER INSERT ON supplier_payments
    WHEN lower(COALESCE(NEW.payment_method,'cash'))='cash'
    BEGIN
      INSERT INTO cashbox_transactions(
        transaction_type,amount_minor,direction,description,created_by,created_at
      ) VALUES(
        'supplier_payment',NEW.amount_minor,'OUT',
        'Supplier payment #' || NEW.id,NEW.created_by,COALESCE(NEW.created_at,NEW.payment_date)
      );
    END;
  """);

  await db.execute('''CREATE TABLE IF NOT EXISTS accounting_journals (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    journal_no TEXT NOT NULL UNIQUE,
    entry_date TEXT NOT NULL,
    source_type TEXT NOT NULL,
    source_id INTEGER,
    description TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'draft' CHECK(status IN ('draft','posted','reversed')),
    created_by INTEGER,
    approved_by INTEGER,
    posted_at TEXT,
    created_at TEXT NOT NULL
  )''');
  await db.execute('''CREATE TABLE IF NOT EXISTS accounting_journal_lines (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    journal_id INTEGER NOT NULL REFERENCES accounting_journals(id) ON DELETE RESTRICT,
    account_code TEXT NOT NULL,
    account_name_snapshot TEXT NOT NULL,
    party_type TEXT CHECK(party_type IN ('customer','supplier')),
    party_id INTEGER,
    debit_minor INTEGER NOT NULL DEFAULT 0 CHECK(debit_minor >= 0),
    credit_minor INTEGER NOT NULL DEFAULT 0 CHECK(credit_minor >= 0),
    description TEXT,
    CHECK((debit_minor > 0 AND credit_minor = 0) OR (credit_minor > 0 AND debit_minor = 0))
  )''');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_journal_lines_journal ON accounting_journal_lines(journal_id)');

  await db.execute('''CREATE TABLE IF NOT EXISTS hr_inventory_condition_events (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE RESTRICT,
    batch_id INTEGER REFERENCES stock_batches(id) ON DELETE RESTRICT,
    condition_type TEXT NOT NULL CHECK(condition_type IN ('damaged','waste','stagnant','expired','near_expiry','good')),
    quantity_base REAL NOT NULL CHECK(quantity_base > 0),
    action TEXT NOT NULL CHECK(action IN ('flag','write_off','restore')),
    reason TEXT,
    approved_by INTEGER,
    approved_at TEXT,
    created_by INTEGER,
    created_at TEXT NOT NULL
  )''');
}
