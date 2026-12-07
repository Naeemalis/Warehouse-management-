# NaeemSoft-WMS — Full Manufacturing, Factory Warehouse, Multi-purpose Products and Cost Accounting Specification

Document type: Functional and accounting requirements baseline.
Status: Detailed requirements captured from the agreed discussion. This document is a specification, not proof that the feature is already implemented or enabled in the APK.
Target repository: Naeemalis/Warehouse-management-
Target branch: feature/wms-three-device-sync

## 0. Purpose and governing principles

The system must support an organization that performs both ordinary commercial trading and in-house manufacturing. The same organization may buy goods, store them, sell some directly, transfer some to production, manufacture new products, store finished goods, and sell those finished goods.

The design must preserve:
1. One product master record per real product; never duplicate a product because it has more than one use.
2. Separate stock balances by actual warehouse/location where required, while keeping the product identity unified.
3. Separate commercial and production cost centres and profit reports.
4. A consolidated institutional report that eliminates internal transfers and internal chargebacks.
5. Complete traceability from supplier/raw-material lots to production orders and finished-product lots, in both directions.
6. Actual production consumption and cost, not assumptions based only on the recipe.
7. Offline-first operation, auditability, permissions, and safe synchronization with the existing WMS.

## 1. Organizational and warehouse model

### 1.1 Commercial warehouse and factory warehouse

Support at minimum:
- Commercial/main warehouse: receives supplier purchases, stores goods, supplies customers, and issues materials to the factory.
- Factory warehouse: receives internal material transfers and direct purchases for production; holds raw materials, auxiliary materials, packaging, work-in-progress custody where applicable, and finished products; can also sell eligible products directly.

A factory is an internal department or cost centre by default, not automatically a separate legal company. The data model must not hard-code the factory as an external supplier/customer. If a later organization requires an independently owned factory, that is a separately configured business relationship, not the default internal-production flow.

A warehouse is a physical/logical stock location. A department/cost centre is an accounting responsibility. They must not be conflated: one cost centre may use multiple locations, and a location may hold stock assigned to different operational purposes if configured.

### 1.2 Stock locations and transfers

- Each stock movement must identify its source and destination location when a transfer occurs.
- Transfer from the commercial warehouse to the factory warehouse decreases source available stock and increases destination stock at the same valuation basis.
- An internal transfer is not a sale, purchase, expense, or institutional revenue.
- Transfer documents require a unique reference, source, destination, item lines, quantities, batch allocations, creator, approver, timestamps, and audit trail.
- Draft/pending transfers do not change available balances.
- Approval/posting must update both locations atomically; never post only one side.
- If both locations are in the same physical warehouse, logical bins/stock ownership may be used, but the ledger must still identify custody/location.

## 2. Product master and multiple product uses

### 2.1 One product identity

A real item such as sugar has one product ID and one master record even if it is:
- sold directly to customers;
- consumed as a raw material;
- used as an auxiliary manufacturing material;
- bought for resale;
- produced internally as an output;
- used as an input for another production order.

The product master must not be cloned to represent these roles.

### 2.2 Product capabilities

Provide separately configurable product-use flags/capabilities:
- Direct sale permitted.
- Production consumption permitted.
- Manufacturing output permitted.
- Purchase/receipt permitted.
- Stock/batch/expiry tracking requirements.
A product may have several capabilities simultaneously. Capabilities control selection and validation; they do not create separate stock records.

### 2.3 Unified identity, location-specific balances

“One product record” does not mean one physical quantity across every warehouse. The same product ID may have balances in the commercial warehouse and factory warehouse. The balance is calculated by product + location + batch + unit/base-unit conversion. Organization-wide stock is the sum of the location balances, without duplicating the product master.

### 2.4 Units and valuation

Use the existing base-unit and product-unit conversion design. Every transaction line snapshots entered unit, conversion factor, base quantity and unit cost at transaction time. Historical quantities/costs must not change if a product's unit setup is later edited. Prevent invalid conversions and negative stock unless a specifically approved policy permits otherwise (default: no negative stock).

## 3. Example: sugar used for sale and production

Assume the factory warehouse holds 1,000 kg of sugar:
- 300 kg issued to a production order;
- 200 kg sold directly to customers;
- 500 kg remains available, before any other movements.

Both operations reference the same sugar product ID and the same location stock ledger:
- Direct sale: customer invoice/issue, revenue and commercial cost of goods sold.
- Production issue: production-order material issue, transfer to WIP, no customer revenue and no sale receivable.

If the sugar is in the commercial warehouse and production needs it, first transfer/issue it internally to the factory warehouse (or use a direct inter-location production issue that records both sides). Do not pretend it was purchased again. If the factory buys sugar directly from an outside supplier, record a factory procurement receipt against the same product ID and factory location.

## 4. Transaction types and document lifecycle

Support distinct purposes, not a generic undifferentiated issue:
- Supplier receipt / purchase.
- Customer sale / customer issue.
- Internal warehouse transfer.
- Production material request.
- Production material issue.
- Production return (unused material returned).
- Production scrap/write-off.
- Production output / finished-goods receipt.
- Customer return and supplier return where applicable.
- Stock adjustment / stocktake with approval.
- Samples or internal consumption as distinct issue purposes.

Each document follows controlled statuses such as draft, pending approval, approved/posted, rejected, cancelled. Only approved/posted transactions affect stock and financial ledgers. Cancellation must reverse the original posted effects through traceable reversal entries; do not delete historical movements. Permissions and audit logs must record who created, submitted, approved, rejected, posted, cancelled, or adjusted each transaction.

Production issue is never treated as a customer sale. It must not create customer revenue, customer receivable, or customer invoice.

## 5. Manufacturing product setup and BOM (Bill of Materials)

### 5.1 Finished-product definition

Before an item is manufactured, define or select its product master record. If it already exists, link the output to that same product. Do not create duplicate product entries when the item is manufactured for the first time.

### 5.2 Versioned recipe

Each manufactured product can have one or more versioned BOM/recipes. A BOM records:
- output product ID;
- standard output quantity/yield;
- component product IDs;
- standard component quantities in base units;
- expected loss/yield assumptions where relevant;
- optional by-products/co-products;
- effective-from/effective-to dates and version;
- notes and approval history.

The BOM is a planning standard. Editing a recipe creates a new version; it must never rewrite the recipe snapshot on historical production orders.

### 5.3 Planned batch calculation

When a user enters a target output, scale BOM component quantities proportionally and show:
- required quantity per material;
- available quantity in the selected factory location;
- batch/expiry availability;
- quantity short;
- estimated material cost;
- estimated labor, energy and overhead if configured.

Example recipe for 1,000 bottles of orange juice:
- orange concentrate: 100 kg;
- sugar: 50 kg;
- water: 200 litres;
- bottles: 1,000 pieces;
- caps: 1,000 pieces;
- labels: 1,000 pieces.
These are example values only, not fixed recipes.

Example grilled chicken batch: user may request 55 units, with planned chicken, oil, garlic, spices, salt, charcoal, packaging and other recipe components. The user can adjust the planned quantities for that specific production order with permission and audit history.

## 6. Production order workflow

Each production order must include:
- unique production-order number;
- finished product and target quantity;
- factory/production line and warehouse;
- BOM version snapshot;
- planned start/end dates;
- responsible employee/team;
- planned components and estimated costs;
- stock availability check and shortage list;
- external procurement requirements;
- linked issue/transfer documents;
- status and approval history.

Recommended lifecycle:
1. Create production order.
2. Select output product and target quantity.
3. Load the approved BOM and scale component quantities.
4. Check stock by location and batch/expiry.
5. Show available, required and shortage quantities.
6. Reserve or request materials according to configured policy.
7. Approve production order and issue materials.
8. Record actual consumption, returns, waste and production output.
9. Review variances and yield.
10. Approve finished-goods receipt.
11. Add approved good output to finished-goods stock under a new production LOT.

A draft or pending order must not alter stock or financial balances. Reservations, if used, are separate from posted consumption and must be released when an order is cancelled.

## 7. Material issue, work in progress, actual consumption and returns

### 7.1 Production material issue

When approved, issue components from the selected warehouse into production/WIP custody, linked to the production order. The issue must capture product ID, quantity, base unit, source location, batch/LOT, expiry, unit valuation, total value and issuing/receiving users.

At this stage, the accounting meaning is a reclassification from raw-material inventory to WIP, not a final expense and not a sale.

### 7.2 Actual consumption

At the end of production, record what was actually consumed by component and source batch. Do not infer actual usage solely from the BOM or from issued quantities. Actual quantities may be higher or lower than planned.

### 7.3 Unused material return

Unused materials must be returned to stock through a production-return document. Preserve original product, batch, expiry and valuation lineage. The return reduces WIP and restores available stock. A return cannot exceed the unconsumed issued quantity for that order/batch.

### 7.4 Waste, rejects and abnormal loss

Record separately:
- normal process loss;
- abnormal loss;
- damaged/spoiled raw material;
- rejected finished output;
- recoverable by-product, if any.

Require quantity, reason, responsible user, date/time and approval according to permissions. Waste must not be silently treated as normal consumption. Reports must distinguish material consumption, recoverable returns, normal yield loss and abnormal loss.

## 8. Production output and finished-goods stock

- Record actual good output, rejected output and by-products separately.
- Approved good output is received into the factory finished-goods location as a new production batch/LOT.
- Finished LOT references the production order and retains production date, expiry date where relevant, quantity, unit cost and quality/approval status.
- Do not create a supplier receipt or fake supplier for internally manufactured goods.
- Finished products can be sold directly after approved receipt.
- A finished product may also be used as a component in another production order if its product capabilities permit.
- Sales should use the configured expiry-aware FIFO/FEFO rule; where expiry is present, nearest-expiry eligible batches should be prioritized according to the system's established policy.
- Finished goods not sold remain inventory at their allocated production cost; they do not create realized profit merely by being manufactured.

## 9. Full LOT traceability and recall

Maintain a many-to-many consumption relation between production orders, source material batches and output batches.

Forward trace:
Finished product LOT -> production order -> every material product, source LOT, supplier, receipt, expiry, quantity consumed, unit cost and value.

Backward trace:
Raw material LOT -> all issue allocations -> production orders -> finished product LOTs and quantities produced.

The system must support queries for:
- all ingredients in a finished batch;
- supplier and receipt origin of each ingredient;
- which finished batches used a recalled/expired/defective input lot;
- remaining stock of a source lot;
- customers/invoices that received affected finished batches, where sales traceability is enabled.

Never use BOM as historical traceability evidence; traceability is based on actual batch allocations recorded at posting.

## 10. Procurement for missing production materials

If materials are available in the factory warehouse, use them. If not:
- show shortages before production approval;
- allow a purchase request linked to the production order;
- allow external procurement specifically for that production order;
- receive purchased items into the factory location using the same product IDs;
- capture supplier, invoice, purchase date, quantity, batch/expiry, actual cost and payment method;
- if the central cashbox pays, record the payment and a payable/advance settlement relationship for the production cost centre;
- if another payment method is used, record it accurately rather than assuming cashbox funding.

The first purchase from a supplier may require more detailed supplier/product setup. Later purchases should suggest that supplier's previously supplied products for faster selection, while allowing new products and suppliers. Supplier history must not restrict legitimate new items.

Do not mix production-specific procurement with ordinary commercial warehouse purchases in reports, while still including both in institution-wide consolidated reports.

## 11. Commercial and production accounting separation

### 11.1 Separate profit centres

Maintain distinct operational results:
- Commercial procurement/warehouse/sales.
- Factory production and factory direct sales.

The institution report consolidates both. Internal material transfers and interdepartmental allocations must be eliminated from consolidated revenue/expense so the institution does not recognize profit from transferring stock to itself.

### 11.2 Internal material transfer valuation

Materials transferred from the commercial warehouse to the factory are valued at the appropriate carrying cost from the inventory valuation method. The commercial warehouse records a reduction in its inventory/location balance; the factory records the corresponding raw-material inventory/WIP value. Do not recognize an internal sale margin unless the organization explicitly configures separate-entity transfer pricing and consolidation eliminations.

### 11.3 Cost of sales and inventory

For direct sales of purchased goods:
- recognize revenue on sale;
- recognize cost of goods sold for the sold quantity using the configured inventory valuation method;
- leave unsold stock in inventory.

For manufactured goods:
- accumulate actual material, direct labor and eligible manufacturing overhead in WIP/finished goods;
- transfer cost to finished-goods inventory when output is approved;
- recognize cost of manufactured goods sold only when the finished goods are sold;
- retain the cost of unsold finished goods in inventory;
- do not recognize manufacturing profit on unsold units.

## 12. Production financing, central cashbox and interdepartmental settlement

The organization may use one central cashbox while tracking separate department accounts.

If the central cashbox pays an external supplier for production materials:
- record the supplier payment once;
- link it to the production order/purchase;
- record the amount funded on behalf of production as a production payable/advance settlement balance due to the central cashbox;
- keep supplier invoice and payment evidence.

If production later repays the cashbox:
- reduce the outstanding payable;
- record the cash movement;
- do not record a second production expense because the purchase/material cost was already recognized in inventory/WIP/cost of sales.

If production revenue is insufficient to repay the amount, the outstanding balance carries forward. Do not force a negative cash balance or erase the payable.

Internal material transferred from the commercial warehouse is not cash expenditure. It is an internal inventory/cost-centre movement. Any internal chargeback must be eliminated in consolidated reporting. The organization can choose whether departments settle such chargebacks in cash or only through internal ledger accounts; the accounting policy must be explicit and must not double-count the cost.

Suggested settlement order, if the organization chooses to use it:
1. settle external cashbox funding actually paid on behalf of production;
2. settle approved interdepartmental balances according to internal policy;
3. retain the remaining result as production-centre profit or loss.
This is a cash/settlement waterfall, not permission to expense the same cost twice.

## 13. Direct labor, employee wages and time allocation

Link employees to production orders, products, production lines and work periods.

Support:
- employee dedicated to one product: allocate approved labor cost to that product;
- employee working on multiple products: distribute labor by recorded actual hours/minutes per production order/product;
- team labor: allocate by recorded work time or another approved measurable driver;
- indirect production supervisor/maintenance staff: allocate to manufacturing overhead using a documented basis;
- general administration: keep as administrative overhead unless a justified allocation basis is approved.

Capture attendance/time records, shift, start/end, break time, overtime and approved adjustments where available. Payroll is accrued for the period even if payment is later. Avoid duplicate cost recognition when payroll is paid: payment settles payroll payable, it does not create a second wage expense.

Product profitability reports can show daily/monthly allocations, but financial statements must allocate eligible production labor between sold output and unsold finished inventory according to the approved costing policy. Do not expense all wages against sold units if part of the labor cost belongs to unsold inventory.

## 14. Electricity and machine energy costing

For each machine, production line or production operation, capture:
- machine/line identifier and name;
- rated electrical power in kW;
- production order and product;
- start and end time and runtime;
- measured meter consumption in kWh when available;
- tariff/cost per kWh and effective period;
- calculated energy cost;
- whether the value is measured or estimated.

If no meter is available:
Estimated kWh = rated kW × runtime hours.
Energy cost = kWh × applicable tariff.

Example only: a 6 kW roasting machine running for 3 hours consumes an estimated 18 kWh. At $0.20/kWh, estimated electricity cost is $3.60.

If the machine serves several products/orders, allocate electricity using measured kWh per order where possible, otherwise machine runtime per order and clearly mark the allocation as estimated. Do not charge all shared-machine electricity to one product.

Support meter readings, tariffs that change over time, and manual correction only with permission and audit history. Avoid double charging when actual machine energy is already included in a general electricity bill allocation; reconcile direct measured consumption and the remaining shared bill.

## 15. Shared overhead, rent, licenses, taxes and other expenses

Create a cost/expense management and allocation function. Each expense type must have its own approved allocation driver; do not apply one arbitrary percentage to all expenses.

Examples:
- Electricity: measured kWh, machine runtime or documented usage.
- Water: meter/actual consumption, or approved production volume proxy.
- Rent: floor area occupied, time used or documented beneficiary allocation.
- Maintenance: machine hours, work orders or equipment usage.
- Shared labor: actual time records.
- Licenses: relevant department/activity and benefit period; prepaid license cost is spread across the covered period.
- Insurance: insured asset/value or covered activity.
- Administrative overhead: approved driver such as headcount, time, area or transaction volume.
- Taxes: classify by legal/accounting nature. Sales tax/VAT collected on behalf of government is a liability, not automatically an operating expense. Other taxes are allocated based on the actual tax and applicable rules.

The allocation engine must support:
- automatic rules with effective dates;
- allocation by amount, percentage, quantity, hours, area, kWh, machine-hours or another defined driver;
- manual allocation/adjustment with authorization;
- documented reason, approver, date and audit history;
- reconciliation so allocated totals equal the source expense amount;
- no double allocation of the same expense.

Costs should be allocated to products/orders and then apportioned between sold output and remaining inventory where they qualify as manufacturing costs. Non-manufacturing period expenses should be expensed according to their nature, not capitalized merely to inflate inventory.

## 16. Product-level profitability and management analysis

For each product and period, report:
- opening and closing quantities;
- quantities produced, sold, returned, rejected and wasted;
- direct-sale revenue;
- manufactured-product revenue;
- actual materials cost;
- direct labor cost;
- machine electricity/energy cost;
- other direct operating costs;
- allocated manufacturing overhead;
- cost of goods sold;
- inventory value remaining;
- gross margin and net result;
- planned versus actual consumption and cost variance;
- yield and waste percentage;
- production cashbox payable/settlement balance where relevant.

Support daily, monthly and annual views. A product may show a loss; do not suppress or carry it forward as profit. Clearly distinguish:
- product contribution/margin;
- manufacturing cost of output;
- cost of sold units;
- period operating expenses;
- net profit/loss after allocated expenses.

The report must not treat unsold finished goods as sales or realized profit. The cost of unsold goods remains in inventory.

## 17. Example end-to-end scenario

A factory has one sugar product record and 1,000 kg in its factory warehouse:
- 300 kg are issued to production order PR-001;
- 200 kg are sold directly to customers;
- 500 kg remain available.

PR-001 plans 1,000 bottles using the approved BOM. It issues required concentrate, sugar, water, bottles, caps and labels. The order records source batches and costs. Actual consumption is entered after production. For illustration, the batch yields 930 good bottles, with rejected output and unused ingredients recorded separately. Unused ingredients are returned to stock; scrap is recorded with reason. The 930 good bottles are received under finished LOT-P001 after approval.

The actual cost of LOT-P001 includes eligible consumed material cost, direct labor, machine energy and allocated manufacturing overhead. Cost per good unit is calculated from the cost assigned to good output under the approved waste/yield policy. When some bottles are sold, only the cost attributable to sold bottles is recognized as cost of goods sold. Unsold bottles remain inventory at cost.

The sugar's direct sale remains a separate commercial sale, while its production consumption is included in the manufacturing cost. Both reference the same sugar product master and the appropriate source batch/location.

## 18. Reports and dashboards

### Commercial warehouse report
- opening stock;
- supplier receipts/purchases;
- transfers to factory;
- direct customer sales;
- returns, damage and adjustments;
- closing stock and valuation;
- commercial sales margin and profit.

### Factory stock and production report
- raw materials received from internal transfers and external purchases;
- direct sales of factory-stock items;
- materials issued to production;
- actual consumed materials;
- unused material returns;
- waste and rejects;
- finished goods received, sold and remaining;
- WIP and finished-goods valuation;
- production cost and profitability.

### Production-order report
- planned BOM and quantities;
- available stock and shortages;
- actual issue, consumption and return by lot;
- labor and time;
- machine and electricity consumption;
- waste, yield and output;
- actual total cost and unit cost;
- variance from standard cost.

### Institution consolidated report
- commercial revenue and cost of sales;
- manufactured goods revenue and cost of sales;
- operating expenses by nature;
- commercial and production profit centres separately;
- combined institutional result;
- inventory and WIP assets;
- cashbox and department balances;
- elimination of internal transfers and internal chargebacks.

### Traceability/recall report
- finished lot ingredients and suppliers;
- input lot to all affected production orders and output lots;
- affected sales/customer deliveries if recorded.

## 19. Permissions, audit and operational controls

Use role/permission checks for:
- create/edit BOM;
- approve BOM;
- create production order;
- approve production order;
- issue/return materials;
- record actual consumption and waste;
- approve finished output;
- perform external production procurement;
- record cashbox funding/repayment;
- allocate/adjust overhead;
- view confidential product profitability/cost reports;
- cancel/reverse posted transactions.

Every sensitive change must preserve before/after values, actor, timestamp, reason and approval. Historical posted orders, BOM snapshots, batch allocations, prices and costs must remain immutable except through authorized reversal/correction entries.

## 20. Offline-first and three-device synchronization

Preserve the existing WMS offline-first architecture and SQLite local database. Production operations must work offline on authorized devices, subject to permissions and local data availability.

- Give every production order and transaction a stable globally unique ID/client-generated UUID in addition to local integer IDs.
- Synchronize dependencies in safe order: product masters/BOM versions, production orders, issue/transfer documents, batch allocations, actual consumption/returns/scrap, output lots and receipts, then accounting/settlements.
- Make posting and sync idempotent; replaying a sync must not double-post stock or accounting.
- Detect concurrent edits to the same order or BOM and require conflict resolution; never silently overwrite posted transactions.
- Preserve audit trails and source-device/user identifiers.
- Keep the established manager/cashier/inventory device model and hotspot-based synchronization behavior; do not introduce a browser employee interface or cloud-only requirement.
- Sync errors must be visible and retryable without losing local records.

## 21. Database and migration design guidance

Before coding, inspect the current schema and services. Add incremental SQLite migrations; never rebuild/drop existing operational tables or erase historical data.

Likely new entities (final names and normalization to be determined after repository-wide inspection):
- product capability/role fields or normalized product-purpose relation;
- warehouse/location and stock-location balance support if not already present;
- BOM headers and BOM component/version rows;
- production orders and order status/history;
- production material requests/issues;
- production consumption allocations by stock batch;
- production returns and scrap events;
- production output/finished lots;
- production-output-to-input-lot traceability links;
- machine/production-line records and energy readings;
- labor/time allocation to production order/product;
- expense allocation rules and allocation entries;
- production cashbox funding/payable/repayment records;
- cost-centre journal references and consolidation-elimination markers.

Do not create duplicate product or stock ledgers if existing tables can be extended safely. Prefer the existing document, movement, batch, audit, permissions and synchronization abstractions where suitable. All financial amounts must use the app's established minor-unit/precision convention; all quantities must use consistent base-unit precision.

## 22. Required acceptance tests before release

1. A multi-purpose sugar item has one product ID, not separate sale and raw-material records.
2. Same sugar stock in the same location is reduced correctly by direct sale and production issue.
3. If sugar is in another warehouse, transfer records both source decrease and destination increase atomically.
4. Production issue moves value to WIP and creates no customer sale/revenue/receivable.
5. Draft/pending orders and documents do not affect posted stock or financial balances.
6. Shortages and expiry restrictions are detected before issue approval.
7. Actual usage differs from BOM without corrupting the recipe or historical order.
8. Unused quantities can be returned only up to the valid unconsumed amount and preserve batch lineage.
9. Scrap, normal loss and abnormal loss are distinguishable and auditable.
10. Finished output cannot exceed approved good output; finished stock is posted only after receipt approval.
11. Finished-lot forward trace and raw-lot backward trace both return correct source allocations.
12. Direct-sale and production use of the same product have distinct accounting treatment.
13. Cost of unsold output remains inventory; only sold quantity generates cost of goods sold.
14. Labor across multiple products is allocated by actual time or approved driver.
15. Electricity calculation supports measured kWh and clearly labelled kW × hours estimates.
16. Shared expenses allocate by their configured driver and reconcile exactly to source expense totals.
17. Taxes and prepaid expenses are classified and periodized correctly.
18. Cashbox funding and repayment do not duplicate expense recognition.
19. Internal transfer and chargeback entries are eliminated from consolidated institutional profit.
20. Cancellation/reversal restores the correct stock and accounting effects without deleting history.
21. Offline transactions sync idempotently across authorized devices with no duplicate postings.
22. Existing product, supplier, customer, receipt, issue, return, batch and historical balances survive migration.
23. Arabic/English/French labels and reports remain consistent with the app's localization conventions.
24. Permission checks and audit logs cover every privileged manufacturing/accounting action.

## 23. Implementation sequence and release gate

Implement in controlled phases:
1. Repository/schema audit and accounting event design.
2. Safe database migration and product capabilities/location stock model.
3. BOM and production-order workflow.
4. Production issue, WIP, actual consumption, return and scrap posting.
5. Finished output lots and bidirectional traceability.
6. Production procurement and cashbox settlement.
7. Labor, machine energy and overhead allocation.
8. Cost-centre and consolidated reports.
9. Offline synchronization, permissions, audit and localization.
10. Automated tests, migration tests, ledger reconciliation and APK build verification.

Do not label the feature implemented or release it for live stock use until all required phases, regression tests, migration validation and build checks pass. A documentation commit alone is not implementation.

## 24. Explicit decisions and items requiring policy configuration

Agreed requirements:
- Product identity is unified across sale and manufacturing use.
- Factory has its own stock function/location and can hold raw materials and finished goods.
- Factory can sell eligible raw materials directly and use some of the same stock in production.
- Production output returns to stock as a traceable finished lot and can be sold.
- Commercial and production results are separate, then consolidated.
- Actual material, labor, energy and shared expense costs must contribute to product profitability.
- Production may buy missing materials externally.
- Central cashbox funding and repayment must be tracked without double expense.
- Actual consumption, not BOM assumptions, drives actual cost and traceability.

Configurable policies (do not invent universal values):
- inventory valuation method (e.g. FIFO or weighted average) consistent with the existing WMS accounting policy;
- FEFO/FIFO batch issue rule for expiry-controlled goods;
- normal versus abnormal production loss treatment;
- overhead allocation driver by expense category;
- whether internal departmental balances are cash-settled or ledger-only;
- tariff schedule and machine-energy measurement method;
- approval thresholds and role permissions;
- treatment of by-products/co-products and rework.

These policy choices must be configurable and audited. The system should provide sensible defaults only where the organization's accounting policy has approved them.

## 25. Unified sales catalogue for commercial and factory stock

The sales cashier must present one unified, searchable catalogue of every active product that is eligible for direct sale and has sellable available stock in at least one enabled stock location. Finished goods received from internal production must appear in this same catalogue alongside products purchased for direct resale. The cashier must not need to switch between a commercial-stock screen and a factory-stock screen.

### User-facing behaviour
- A product has one master product record and one product ID, regardless of whether it was purchased for resale, produced internally, or is used both as a raw material and a saleable item.
- Show one product card per product ID in the sales cashier, even when stock exists in multiple locations or lots.
- Search, barcode lookup, product name, category, units and configured sale prices use the shared product master.
- Products with no approved sellable stock are not selectable for a sale. Draft production output, pending finished-goods receipt, quarantined/rejected output and expired stock are excluded from sellable availability.
- A product's visible available quantity is the sum of eligible quantities across locations only when the cashier is permitted to sell from those locations. The detail/selection step must retain location and batch allocations; a single displayed total must never erase the source identity.
- At checkout, allocate stock from the configured permitted source locations using the institution's approved batch policy (FEFO for expiry-controlled items where configured; otherwise the configured FIFO/valuation policy). The source location and batch allocations are stored on the approved sale movement.
- If more than one location is available and the cashier's role cannot sell from all of them, show only authorized stock. If the selected source cannot fulfil the quantity, the cashier must not silently oversell or draw from an unauthorized location.
- The same product may be sold directly from the factory stock, while other units of that product are consumed by manufacturing. Sale and production issue remain distinct transaction types and accounting events.

### Posting and accounting
- A finished product becomes available to the sales catalogue only after its production order is completed and its finished-goods receipt is approved and posted into the factory stock location as a traceable production lot.
- A sale reduces the exact location and batch balances allocated to that sale. It posts revenue and cost of goods sold using the approved inventory valuation method.
- The cost of a factory-produced item comes from its approved actual production cost. The cost of a purchased resale item comes from its inventory valuation. These costs must not be conflated merely because both items appear in the same cashier.
- The sales invoice and consolidated sales report include both sources. Reports must retain source-location/source-type dimensions so management can separately inspect commercial-stock sales and factory-output sales without duplicating revenue.
- A transfer between commercial and factory locations is not a sale and must not create sales revenue, customer receivables or cost of goods sold.
- Returns and cancellations must reverse the original sale's location, lot, valuation and accounting allocations through auditable reversal movements.

### Data and authorization prerequisites
- Stock availability and movements must be location-aware (at minimum product + location + batch + base unit); do not simulate locations with duplicate product records or text labels.
- Production finished-goods receipt must create a production-origin lot linked to its production order and actual cost.
- Sale approval must atomically validate and post allocations across the permitted locations, preventing two devices from selling the same available quantity.
- Offline synchronization must preserve the same document UUID, location IDs, lot IDs and allocation identities and must be idempotent.
- The sales cashier must use the existing product catalogue and document workflow; do not create a second product catalogue or a separate factory-only sales cashier.

### Acceptance tests specific to unified sales
1. A purchased product and a factory-produced product both appear in the same sales cashier when eligible stock exists.
2. The same product held in two locations appears once, not as duplicate product cards.
3. Displayed availability is the sum of only authorized, approved, non-expired, sellable stock.
4. A sale from factory stock reduces only the allocated factory lots; commercial stock remains unchanged.
5. A sale from commercial stock reduces only the allocated commercial lots; factory stock remains unchanged.
6. Production consumption and direct sale of the same product reduce the correct lots independently and post different accounting events.
7. Pending or rejected production output never appears as available sale stock.
8. Mixed-location allocation is allowed only when the cashier's permission and configured policy allow it, and every allocation is recorded.
9. Cost of goods sold for factory output uses approved actual production cost; purchased resale stock uses its inventory valuation.
10. Unified sales totals reconcile to the sum of commercial-source and factory-source sales without double counting.
11. Return/cancellation reverses the original source-location, lot and cost allocations.
12. Offline retry across devices cannot duplicate a sale or overspend a location/batch balance.

Implementation note: this section defines the required behaviour. It is not evidence that location-aware inventory or production posting has already been implemented. The release gate in section 23 remains mandatory.
