# PDF Print Pagination Standard

All WMS print and PDF export actions must use content-driven pagination.

## Required behavior
- Never truncate, omit, or shrink a data set merely to force it onto one page.
- Long reports and ledgers flow onto as many A4 pages as their content requires.
- Use `pw.MultiPage` for variable-length documents.
- Put pageable tables directly in the MultiPage build list; do not wrap a long table in a non-splittable Directionality/Container/Column wrapper.
- Build long tables with `pw.TableHelper.fromTextArray` and `headerCount: 1` so the column header repeats on subsequent pages.
- Preserve every data row and the selected sort order.
- Keep page numbers and developer footer on every page. Keep organization identity and report/document title visible at the start; repeat table headers on continuation pages.
- Preserve Arabic, English, and French text direction and fonts.
- Both printer output and PDF sharing/export must use the same paginated PDF bytes.

## Covered print flows
- Remaining inventory report.
- Daily financial result report.
- Period receiving, sales, and issue reports, including invoice and item detail tables.
- Goods receipt, issue, sales, and return documents.
- Supplier and customer statements.
- Employee financial ledger.

## Implementation rule for new print actions
Any future print/export button must follow this standard before it is considered complete. A new report with a variable-length list must be tested with enough records to cross multiple pages; verify no rows are lost and table headers repeat.
