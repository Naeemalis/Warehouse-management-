# Manufacturing, Multi-purpose Products, and Cost Accounting

Status: approved functional specification; implementation is staged and must not be treated as live-stock functionality until the application migration, operations, UI, tests, and device-sync coverage are complete.

## 1. One product master, one stock balance

A product is stored once in `products`. Its permitted roles are independent capabilities, not duplicate product records:

- `can_sell_directly`: may be sold to a customer without manufacturing.
- `can_be_consumed_in_production`: may be selected as a BOM component or production material.
- `can_be_manufactured`: may be selected as a production output.
- A product may have more than one capability at the same time.

Example: sugar is one product with direct-sale and production-consumption capabilities. Receipt adds to the same product stock. A direct sale and a production issue are separate ledger events against that same stock balance.

Never create a shadow product or a second stock balance merely because the product has multiple uses.

## 2. Distinct transaction purposes

Every posted movement must preserve its business purpose and source document:

- Customer sale / ordinary issue: customer delivery and commercial cost of goods sold.
- Production material issue: transfer from available raw-material stock into work in progress (WIP), linked to a production order.
- Production return: unused material returned from WIP to available stock, retaining its original product and batch lineage.
- Production scrap: material written off with a reason and approval.
- Finished-goods receipt: approved production output received into stock as a new production lot.
- Internal warehouse transfer: location/custody movement only; not revenue or expense.

Production issue is not a sale, and it must not create customer revenue or customer receivables.

## 3. BOM and production orders

A bill of materials (BOM) is a versioned standard recipe for a finished product. It defines component product IDs, base-unit quantities, expected yield, and optional effective dates. A production order snapshots the BOM version and quantities at creation, so later recipe edits cannot rewrite historical orders.

Each order records:
- finished product and target quantity;
- planned component quantities and estimated costs;
- stock availability and shortages before approval;
- approved material issue documents;
- actual consumed quantities by component and source batch;
- unused material returned;
- waste/scrap and reason;
- actual good output and rejected output;
- production start/end, operator, machine and status.

Actual consumption must be recorded independently of the BOM. BOM quantities are planning standards, not proof of actual use.

## 4. Batch and recall traceability

Each raw-material issue allocation retains product ID, source batch/LOT, supplier/receipt reference, expiry date, quantity and cost. Each finished production lot points to its production order. The system must support both queries:

1. Finished lot -> all consumed material lots, suppliers, expiry dates and quantities.
2. Raw-material lot -> all production orders and finished lots that consumed it.

Finished goods enter available stock only after production receipt approval. Sales consume finished lots using the configured expiry-aware FIFO policy.

## 5. Production costing and cost centres

Commercial activity and production are separate operational profit centres. Their results are shown separately and consolidated at institution level. Internal transfers are eliminated from consolidated revenue and expense.

Production cost includes:
- actual consumed materials, valued from source inventory layers;
- direct labor allocated by actual time or approved direct assignment;
- machine energy, measured meter kWh where available, otherwise machine kW multiplied by runtime hours;
- other direct production costs;
- allocated manufacturing overhead using a documented driver.

Shared expenses must use an appropriate driver per expense type, not one arbitrary percentage for all costs. Examples: metered kWh or machine hours for electricity; floor area for rent; actual time for labor; measured usage for water; machine hours for maintenance. License costs are spread over their benefit period. Taxes are classified by their legal/accounting nature; tax collected on behalf of a government is not automatically a production expense.

Costs attributable to unsold finished goods remain in inventory. Cost of goods sold is recognized only for quantities sold. Waste and abnormal loss are separately visible and treated according to the approved accounting policy.

## 6. Cashbox and interdepartmental settlement

A central cashbox may fund external purchases made specifically for production. Such funding creates a production payable to the cashbox, with supplier, invoice, amount, date and payment evidence.

Repayment is a settlement of the payable, not a second expense. Internal material transfers are cost-centre allocations, not cash purchases and not institutional revenue. Consolidated reporting must eliminate internal charges and prevent double counting.

## 7. Electricity capture

For each machine or production operation, store machine name, rated kW, start/end time, measured kWh (when a meter is available), tariff and calculated cost. If no meter is available, estimate kWh = rated kW × runtime hours, clearly marked as estimated. If a shared machine serves several products, allocate by measured consumption or runtime per order.

## 8. Reports

Provide daily, monthly and annual views by product, production order, production centre, commercial centre and institution:
- planned versus actual material usage;
- material, labor, energy and overhead cost;
- yield, waste and returns;
- finished quantity, sold quantity and closing stock;
- revenue, cost of goods sold, gross margin and net result;
- outstanding production payable to the cashbox;
- consolidated result with internal transactions eliminated.

## 9. Controls and acceptance tests

- One product ID and one stock balance for a multi-purpose item such as sugar.
- A production issue reduces available stock and increases WIP; it creates no sale revenue.
- Direct sale of the same product reduces the same available stock and posts commercial revenue/COGS.
- Production issue, return, consumption, scrap and output are posted atomically with audit history.
- No negative stock; shortages are shown before approval.
- A draft or pending order does not change stock or accounting balances.
- Actual material usage can differ from BOM and remains auditable.
- Finished-goods receipt cannot exceed approved good output.
- Lot traceability works in both directions.
- Unsold output remains inventory at allocated cost; no profit is recognized until sale.
- Cashbox repayment does not duplicate production expense.
- Offline transactions and their dependencies synchronize idempotently across the authorized devices.
- Existing products and historical documents remain intact after migration.

## 10. Implementation boundary

This document records the approved business rules. It is not evidence that production screens, database migrations, posting services, accounting integration, or synchronization have already been implemented. Those require staged code changes and automated migration/ledger/traceability tests before enabling the feature for live operation.
