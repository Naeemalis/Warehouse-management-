import 'package:sqflite/sqflite.dart';

/// Isolated accounting foundation. Monetary columns use the WMS canonical
/// integer scale (x1000); this schema does not post operational transactions.
Future<void> createAccountingSchema(DatabaseExecutor db) async {
  await db.execute('''CREATE TABLE IF NOT EXISTS accounting_accounts (
    account_code TEXT PRIMARY KEY,
    name_ar TEXT NOT NULL,
    name_en TEXT NOT NULL,
    name_fr TEXT NOT NULL,
    account_type TEXT NOT NULL CHECK(account_type IN ('asset','liability','equity','revenue','expense')),
    normal_balance TEXT NOT NULL CHECK(normal_balance IN ('debit','credit')),
    parent_code TEXT REFERENCES accounting_accounts(account_code) ON DELETE RESTRICT,
    is_system INTEGER NOT NULL DEFAULT 0 CHECK(is_system IN (0,1)),
    is_active INTEGER NOT NULL DEFAULT 1 CHECK(is_active IN (0,1)),
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
  )''');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_accounting_accounts_parent ON accounting_accounts(parent_code,is_active)');

  await db.execute('''CREATE TABLE IF NOT EXISTS accounting_opening_sessions (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    session_no TEXT NOT NULL UNIQUE,
    effective_date TEXT NOT NULL,
    currency_code TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'draft' CHECK(status IN ('draft','approved','cancelled')),
    notes TEXT,
    journal_id INTEGER UNIQUE REFERENCES accounting_journals(id) ON DELETE RESTRICT,
    created_by INTEGER,
    created_at TEXT NOT NULL,
    approved_by INTEGER,
    approved_at TEXT
  )''');
  await db.execute('''CREATE TABLE IF NOT EXISTS accounting_opening_lines (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    session_id INTEGER NOT NULL REFERENCES accounting_opening_sessions(id) ON DELETE RESTRICT,
    account_code TEXT NOT NULL REFERENCES accounting_accounts(account_code) ON DELETE RESTRICT,
    party_type TEXT CHECK(party_type IN ('customer','supplier')),
    party_id INTEGER,
    asset_reference TEXT,
    description TEXT,
    debit_minor INTEGER NOT NULL DEFAULT 0 CHECK(debit_minor >= 0),
    credit_minor INTEGER NOT NULL DEFAULT 0 CHECK(credit_minor >= 0),
    created_at TEXT NOT NULL,
    CHECK((debit_minor > 0 AND credit_minor = 0) OR (credit_minor > 0 AND debit_minor = 0)),
    CHECK((party_type IS NULL AND party_id IS NULL) OR (party_type IS NOT NULL AND party_id IS NOT NULL))
  )''');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_accounting_opening_lines_session ON accounting_opening_lines(session_id,account_code)');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_accounting_opening_lines_party ON accounting_opening_lines(party_type,party_id)');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_journal_lines_party ON accounting_journal_lines(party_type,party_id)');

  await db.execute("""
    CREATE TRIGGER IF NOT EXISTS trg_journal_line_party_validate_insert
    BEFORE INSERT ON accounting_journal_lines
    WHEN
      (NEW.party_type IS NULL AND NEW.party_id IS NOT NULL) OR
      (NEW.party_type IS NOT NULL AND NEW.party_id IS NULL) OR
      (NEW.party_type='customer' AND NEW.account_code!='1200') OR
      (NEW.party_type='supplier' AND NEW.account_code!='2100') OR
      (NEW.party_type='customer' AND NOT EXISTS(SELECT 1 FROM customers WHERE id=NEW.party_id)) OR
      (NEW.party_type='supplier' AND NOT EXISTS(SELECT 1 FROM suppliers WHERE id=NEW.party_id))
    BEGIN SELECT RAISE(ABORT,'Invalid journal party dimension'); END
  """);
  await db.execute("""
    CREATE TRIGGER IF NOT EXISTS trg_journal_line_party_validate_update
    BEFORE UPDATE ON accounting_journal_lines
    WHEN
      (NEW.party_type IS NULL AND NEW.party_id IS NOT NULL) OR
      (NEW.party_type IS NOT NULL AND NEW.party_id IS NULL) OR
      (NEW.party_type='customer' AND NEW.account_code!='1200') OR
      (NEW.party_type='supplier' AND NEW.account_code!='2100') OR
      (NEW.party_type='customer' AND NOT EXISTS(SELECT 1 FROM customers WHERE id=NEW.party_id)) OR
      (NEW.party_type='supplier' AND NOT EXISTS(SELECT 1 FROM suppliers WHERE id=NEW.party_id))
    BEGIN SELECT RAISE(ABORT,'Invalid journal party dimension'); END
  """);

  // Fixed-asset register only: depreciation/disposal posting is deliberately
  // disabled until its dedicated workflow and reconciliation tests are added.
  await db.execute('''CREATE TABLE IF NOT EXISTS accounting_fixed_assets (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    asset_code TEXT NOT NULL UNIQUE,
    asset_name TEXT NOT NULL,
    asset_category TEXT NOT NULL,
    acquisition_date TEXT NOT NULL,
    in_service_date TEXT,
    acquisition_cost_minor INTEGER NOT NULL CHECK(acquisition_cost_minor > 0),
    residual_value_minor INTEGER NOT NULL DEFAULT 0 CHECK(residual_value_minor >= 0),
    useful_life_months INTEGER NOT NULL CHECK(useful_life_months > 0),
    depreciation_method TEXT NOT NULL DEFAULT 'straight_line' CHECK(depreciation_method IN ('straight_line')),
    accumulated_depreciation_minor INTEGER NOT NULL DEFAULT 0 CHECK(accumulated_depreciation_minor >= 0),
    asset_account_code TEXT NOT NULL REFERENCES accounting_accounts(account_code) ON DELETE RESTRICT,
    accumulated_depreciation_account_code TEXT REFERENCES accounting_accounts(account_code) ON DELETE RESTRICT,
    depreciation_expense_account_code TEXT REFERENCES accounting_accounts(account_code) ON DELETE RESTRICT,
    status TEXT NOT NULL DEFAULT 'draft' CHECK(status IN ('draft','active','disposed')),
    disposal_date TEXT,
    disposal_proceeds_minor INTEGER NOT NULL DEFAULT 0 CHECK(disposal_proceeds_minor >= 0),
    notes TEXT,
    created_by INTEGER,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    CHECK(residual_value_minor <= acquisition_cost_minor),
    CHECK(accumulated_depreciation_minor <= acquisition_cost_minor - residual_value_minor)
  )''');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_accounting_fixed_assets_status ON accounting_fixed_assets(status,asset_category)');

  // Seed a compact, stable starter chart. Codes are intentionally independent
  // of translated labels and can be extended without changing operational data.
  final now = DateTime.now().toIso8601String();
  const accounts = <Map<String, Object?>>[
    {'account_code':'1000','name_ar':'الأصول','name_en':'Assets','name_fr':'Actifs','account_type':'asset','normal_balance':'debit','parent_code':null},
    {'account_code':'1100','name_ar':'النقدية والصندوق','name_en':'Cash and cashbox','name_fr':'Trésorerie et caisse','account_type':'asset','normal_balance':'debit','parent_code':'1000'},
    {'account_code':'1200','name_ar':'العملاء','name_en':'Accounts receivable','name_fr':'Clients','account_type':'asset','normal_balance':'debit','parent_code':'1000'},
    {'account_code':'1300','name_ar':'المخزون','name_en':'Inventory','name_fr':'Stocks','account_type':'asset','normal_balance':'debit','parent_code':'1000'},
    {'account_code':'1500','name_ar':'الأصول الثابتة','name_en':'Fixed assets','name_fr':'Immobilisations','account_type':'asset','normal_balance':'debit','parent_code':'1000'},
    {'account_code':'1590','name_ar':'مجمع الإهلاك','name_en':'Accumulated depreciation','name_fr':'Amortissements cumulés','account_type':'asset','normal_balance':'credit','parent_code':'1500'},
    {'account_code':'2000','name_ar':'الالتزامات','name_en':'Liabilities','name_fr':'Passifs','account_type':'liability','normal_balance':'credit','parent_code':null},
    {'account_code':'2100','name_ar':'الموردون','name_en':'Accounts payable','name_fr':'Fournisseurs','account_type':'liability','normal_balance':'credit','parent_code':'2000'},
    {'account_code':'2200','name_ar':'المصروفات المستحقة','name_en':'Accrued expenses','name_fr':'Charges à payer','account_type':'liability','normal_balance':'credit','parent_code':'2000'},
    {'account_code':'3000','name_ar':'حقوق الملكية','name_en':'Equity','name_fr':'Capitaux propres','account_type':'equity','normal_balance':'credit','parent_code':null},
    {'account_code':'3100','name_ar':'رأس المال','name_en':'Owner capital','name_fr':'Capital du propriétaire','account_type':'equity','normal_balance':'credit','parent_code':'3000'},
    {'account_code':'3200','name_ar':'الأرباح المحتجزة','name_en':'Retained earnings','name_fr':'Résultats reportés','account_type':'equity','normal_balance':'credit','parent_code':'3000'},
    {'account_code':'4000','name_ar':'الإيرادات','name_en':'Revenue','name_fr':'Produits','account_type':'revenue','normal_balance':'credit','parent_code':null},
    {'account_code':'4100','name_ar':'إيرادات المبيعات','name_en':'Sales revenue','name_fr':'Chiffre d’affaires','account_type':'revenue','normal_balance':'credit','parent_code':'4000'},
    {'account_code':'4200','name_ar':'فائض تسوية المخزون','name_en':'Inventory adjustment gain','name_fr':'Gain sur ajustement de stock','account_type':'revenue','normal_balance':'credit','parent_code':'4000'},
    {'account_code':'5000','name_ar':'المصروفات','name_en':'Expenses','name_fr':'Charges','account_type':'expense','normal_balance':'debit','parent_code':null},
    {'account_code':'5100','name_ar':'تكلفة البضاعة المباعة','name_en':'Cost of goods sold','name_fr':'Coût des marchandises vendues','account_type':'expense','normal_balance':'debit','parent_code':'5000'},
    {'account_code':'5200','name_ar':'مصروف الإهلاك','name_en':'Depreciation expense','name_fr':'Dotations aux amortissements','account_type':'expense','normal_balance':'debit','parent_code':'5000'},
    {'account_code':'5300','name_ar':'مصروف الهدر والتالف والمنتهي','name_en':'Inventory write-off expense','name_fr':'Charges de pertes de stock','account_type':'expense','normal_balance':'debit','parent_code':'5000'},
    {'account_code':'5400','name_ar':'مصروف عجز الجرد','name_en':'Inventory shortage expense','name_fr':'Charge de déficit de stock','account_type':'expense','normal_balance':'debit','parent_code':'5000'},
  ];
  for (final account in accounts) {
    await db.insert('accounting_accounts', {
      ...account,
      'is_system': 1,
      'is_active': 1,
      'created_at': now,
      'updated_at': now,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  // A posted opening session is immutable, including its detail rows.
  await db.execute("""
    CREATE TRIGGER IF NOT EXISTS trg_opening_session_no_update_after_approval
    BEFORE UPDATE ON accounting_opening_sessions
    WHEN OLD.status='approved'
    BEGIN SELECT RAISE(ABORT,'Approved opening session is immutable'); END
  """);
  await db.execute("""
    CREATE TRIGGER IF NOT EXISTS trg_opening_session_no_delete_after_approval
    BEFORE DELETE ON accounting_opening_sessions
    WHEN OLD.status='approved'
    BEGIN SELECT RAISE(ABORT,'Approved opening session is immutable'); END
  """);
  await db.execute("""
    CREATE TRIGGER IF NOT EXISTS trg_opening_line_no_insert_after_approval
    BEFORE INSERT ON accounting_opening_lines
    WHEN (SELECT status FROM accounting_opening_sessions WHERE id=NEW.session_id)='approved'
    BEGIN SELECT RAISE(ABORT,'Approved opening session is immutable'); END
  """);
  await db.execute("""
    CREATE TRIGGER IF NOT EXISTS trg_opening_line_no_update_after_approval
    BEFORE UPDATE ON accounting_opening_lines
    WHEN (SELECT status FROM accounting_opening_sessions WHERE id=OLD.session_id)='approved'
      OR (SELECT status FROM accounting_opening_sessions WHERE id=NEW.session_id)='approved'
      OR OLD.session_id != NEW.session_id
    BEGIN SELECT RAISE(ABORT,'Approved opening session is immutable'); END
  """);
  await db.execute("""
    CREATE TRIGGER IF NOT EXISTS trg_opening_line_no_delete_after_approval
    BEFORE DELETE ON accounting_opening_lines
    WHEN (SELECT status FROM accounting_opening_sessions WHERE id=OLD.session_id)='approved'
    BEGIN SELECT RAISE(ABORT,'Approved opening session is immutable'); END
  """);
}
