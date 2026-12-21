# Accounting foundation and opening-balance cutover

Status: approved design baseline; implementation has not started.
Base branch: `feature/shared-warehouse-onboarding`
Working branch: `feature/accounting-foundation`

## Non-negotiable operating rule

Operational transactions are entered once in the existing WMS modules. The accounting layer records their financial effects automatically. It must not ask users to re-enter purchases, sales, receipts, issues, payments, returns, or manufacturing orders.

Do not replace or rewrite the existing operational screens or tables to introduce accounting. Extend the database and add accounting services/screens in isolated files. Any operational integration must be minimal, atomic, idempotent, and covered by tests.

## Existing structures confirmed in source

- SQLite database currently opens at schema version 36 in `lib/data/wms_database.dart`.
- `createHrSchema(db)` creates:
  - `cashbox_transactions`
  - `accounting_journals`
  - `accounting_journal_lines`
- Journal headers currently have `journal_no`, `entry_date`, `source_type`, `source_id`, `description`, `status`, approval and timestamps.
- Journal lines currently store `account_code`, account-name snapshot, debit and credit in the application's minor-unit storage.
- Existing cashbox triggers add cash customer receipts and cash supplier payments to `cashbox_transactions`.
- Existing opening inventory is managed separately by `opening_stock_sessions` and `opening_stock_lines`; approval posts an opening stock receipt to the normal stock movement/FIFO pipeline.
- The money storage setting is `money_storage_scale=1000`; accounting amounts must use the same integer minor-unit scale and must never mix display currency values with stored values.
- The existing operational schema and screens remain authoritative for operational documents and stock movements.

## Cutover principle: one effective date, no historical reposting

The accounting ledger starts from one explicitly approved effective date (cutover date). Transactions before that date are represented by opening balances, not by automatically replaying every historical document. Transactions on and after that date are posted by the accounting integration exactly once.

The cutover must be performed on the primary device and replicated using the existing safe synchronization process only after the accounting data's sync behavior is verified. Do not introduce accounting writes on secondary devices before consistency and conflict behavior are tested.

## Opening-balance package

A cutover session must be a draft until all sections are entered and reconciled. It must contain:

1. Cash: physical counted cash at the cutover date, reconciled to the existing cashbox balance. Any difference requires a documented cash-count adjustment; never silently overwrite the old balance.
2. Bank balances: only if bank accounts are actually used.
3. Inventory: quantity and cost valuation at the cutover date, reconciled to existing stock batches/FIFO. Existing approved opening-stock receipts must not be added a second time as a separate inventory asset.
4. Accounts receivable: opening balance per customer, not just one aggregate figure.
5. Accounts payable: opening balance per supplier, per supplier.
6. Other assets: prepayments, deposits, equipment, vehicles, furniture, and other owned assets, each supported by a value and evidence/reference.
7. Liabilities: accrued expenses, unpaid payroll, loans, customer advances, and other obligations where applicable.
8. Equity: owner capital and prior retained earnings. The balancing amount must be explained and approved; never create an unexplained suspense plug automatically.

The package must retain source notes/evidence, creator, approver, timestamps, effective date, currency, and a clear status. It may be approved only once. After approval, changes require a documented reversal/correction, not editing the posted opening journal.

## Accounting data model requirements

Before journal posting is enabled, provide:
- Chart of accounts with stable unique account codes, account type (asset/liability/equity/revenue/expense), normal balance, parent account, active flag, and localized names.
- Journal header and lines linked to a source identity. Enforce uniqueness for a source posting (or a dedicated posting key) so retrying a transaction cannot duplicate a journal.
- Posting validation: at least two lines, positive amounts, one side per line, total debits equal total credits, valid active accounts, and immutable posted entries.
- Reversal linkage and audit trail.
- General-ledger and trial-balance queries based only on posted journals.
- Opening-balance batch and per-account/per-party/per-asset detail records; approval creates one balanced opening journal (or a rigorously defined set of linked opening journals) atomically.
- Fixed-asset register with acquisition cost, in-service date, residual value, useful life, depreciation method, accumulated depreciation, carrying value, disposal and audit trail.

## Required accounting treatment

- Inventory purchase: debit inventory/appropriate landed-cost asset; credit cash or supplier payable.
- Sale: debit cash/receivable and credit sales revenue; separately debit cost of goods sold and credit inventory using the exact FIFO cost of the issued stock.
- Customer collection: debit cash and credit that customer's receivable.
- Supplier payment: debit that supplier's payable and credit cash.
- Internal production transfer: debit finished goods inventory and credit raw-material inventory plus eligible production-cost allocations. It does not create sales revenue or profit.
- Operating expense: debit the correct expense/asset account and credit cash or payable.
- Fixed-asset acquisition: debit fixed asset and credit cash/payable. Depreciation: debit depreciation expense and credit accumulated depreciation.
- Returns, stock adjustments, write-offs, and manufacturing losses must reverse or recognize only the original economic effect once. No duplicate loss or cost recognition.

## Safety and acceptance gates

1. First add schema/service tests on a separate feature branch; do not change operational behavior.
2. Run analyze, all tests, and release build. Do not weaken CI or skip checks.
3. Test migration from a copy of a real version-36 database and verify every existing table, balance, and document remains unchanged.
4. Test opening balances with a deliberately small fixture and prove:
   - total debits = total credits;
   - stock valuation is not double-counted;
   - customer and supplier balances reconcile by party;
   - cash reconciles to physical count;
   - assets less liabilities equals equity;
   - approval is idempotent and cannot be repeated;
   - draft sessions have no ledger effect.
5. Only after those tests pass may the first operational source be connected to automatic posting.
6. Do not describe the accounting module as complete until every source type is integrated and a full end-to-end financial reconciliation passes.

## Current scope boundary

This work is accounting for the existing single-warehouse WMS, not a conversion to a broad ERP. Do not add banking, investment, tax, multi-branch, or unrelated HR features unless separately requested.
