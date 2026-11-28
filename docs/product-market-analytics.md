# Product Performance & Market Intelligence

## Purpose

Add a decision-support module to NaeemSoft WMS that combines the institution's verified operational history with separately captured market intelligence. The module must help management understand product performance, unmet demand, competitor positioning, geographic coverage, market share, and profitable growth/import opportunities.

This is an offline-first SQLite feature. It does not introduce a backend, cloud database, or a second inventory ledger.

## Competitor field observations

The competitor workspace now includes field capture for:
- **Competitor branches**: competitor, branch name, address, and optional market-area link (competitor_branches).
- **Competitor product identity**: external product name and its mapped internal WMS product (competitor_products). Recording the first price creates the competitor-product record and stores the observed unit/quantity basis.
- **Branch-level prices**: price in minor currency units, ISO three-letter currency code, comparable quantity in internal base units, observation timestamp, and optional branch (competitor_price_observations).
- **Availability observations**: available / low stock / out of stock / unknown, observation timestamp, confidence score (0–100), notes/source, competitor product, and optional branch (competitor_availability_observations).

Repository methods:
- saveCompetitorBranch
- listCompetitorBranches
- saveCompetitorProduct
- recordCompetitorPrice
- listCompetitorProductsForUser
- recordCompetitorAvailability
- listCompetitorAvailabilityObservations

Data-integrity rule: a branch attached to a price or availability observation must belong to the same competitor as the selected competitor product. The repository enforces this rule even if a caller bypasses the UI. Branch and product lists are filtered by the explicit confidential-competitor permission; hidden competitor records must not leak through observation history.

Interpretation: an availability observation is a time-stamped field report, not a live inventory feed. The latest observation should be interpreted with its observation date and confidence score. No competitor stock quantity is inferred from the status.
## Landed-cost import scenarios

Planning scenarios contain multiple product lines and shipment charges. Each product line records quantity in the WMS base unit, supplier unit cost in minor currency units, and optional weight/volume per base unit. Every line and charge in one scenario uses the same declared three-letter currency; exchange rates are not inferred.

Freight, customs, insurance, handling and other charges each select an allocation basis: value (goods value), weight, volume, quantity, or equal per product line. Weight/volume allocation is rejected when the required measurements are missing. Rounding remainder is assigned to the final line so allocations reconcile exactly to the entered charge. The repository calculates landed total and landed unit cost.

These scenarios are planning estimates only: they do not create a receipt, stock movement, payable, or supplier balance. Actual purchase cost remains sourced from approved WMS receipts. Creation requires market.decisions.manage; reading requires market.analytics.view. No purchase is triggered automatically.

## Landed-cost implementation map

| File / method | Responsibility | Main fields |
|---|---|---|
| `lib/data/market_analytics_schema.dart` — `createLandedCostSchema` | Creates the planning tables and indexes | Scenario header, product lines, shipment charges |
| `lib/data/wms_database.dart` | Database version 13; creates the tables on fresh install and migrates databases below version 13 | `version`, `oldVersion < 13` |
| `lib/data/market_analytics_database.dart` — `saveLandedCostScenario` | Validates permissions, products, supplier and all input values; writes a complete scenario atomically | `scenario_name`, `supplier_id`, `currency_code`, `quantity_base`, `supplier_unit_cost_minor`, `weight_grams_per_base`, `volume_cm3_per_base`, `charge_type`, `amount_minor`, `allocation_method` |
| Same repository — `landedCostScenarioBreakdown` | Calculates each line's goods value, allocated shipment costs, landed total and landed cost per base unit | `goods_cost_minor`, `allocated_extra_cost_minor`, `landed_total_cost_minor`, `landed_unit_cost_minor` |
| `lib/product_market_analytics_screen.dart` — Opportunities tab | Captures multi-product shipment estimates and charges; opens the allocation breakdown | Scenario name, currency, supplier, product, base quantity, supplier unit cost, optional weight/volume, charge type/value/allocation basis |
 
**Permission boundary:** creating a scenario requires `market.decisions.manage`; reading the scenario list and breakdown requires `market.analytics.view`. Admin/Super Admin roles receive neither permission implicitly.

**Calculation controls:** value allocation uses line goods value; weight and volume allocation require the corresponding measurement on every line; quantity allocation uses normalized base quantity; equal allocation uses one equal share per product line. Monetary inputs are converted to minor units at entry. Each charge is allocated independently, and the final line receives the rounding remainder so the distributed amount exactly equals the charge amount.

**Known limitation:** one currency is declared per scenario. No exchange-rate conversion is performed. Product selling-price comparison, projected gross margin, demand coverage and a formal approve/defer/reject import workflow remain follow-up work; they must not be displayed as reliable until the institution currency and the comparable sales-price source are explicitly confirmed.

## Supplier sourcing terms and quotes

The procurement planning workspace reuses the existing suppliers and products master data. It does not create a duplicate supplier or product ledger.

Each supplier/product pair stores the latest sourcing terms in supplier_product_terms:
- Lead time in calendar days.
- Minimum order quantity normalized to the WMS product base unit.
- Quoted unit cost stored in minor currency units, with a three-letter currency code.
- Quote validity date and free-text conditions/notes.

The UI is available only to users with market.demand.manage. The unique supplier/product key means this table represents the latest saved terms for that pair, not a full immutable quote-history ledger. Approved receipts remain the authoritative source for actual purchase costs; supplier quotes are planning inputs only.

Repository methods: listMarketSuppliers and listSupplierProductTerms provide permission-gated reads; saveSupplierProductTerms validates and saves the latest terms.
## Existing WMS data to reuse

The current application database already contains:

- `products` and `product_units`: product identity and unit conversion snapshots.
- `documents` and `document_lines`: receipt, issue, sales, and return documents.
- `stock_movements`, `stock_batches`, and `stock_movement_allocations`: approved stock movement and batch traceability.
- `suppliers`, `customers`, `supplier_payments`, and `customer_payments`.
- `permissions`, `role_permissions`, and `user_permissions`.

Do not duplicate these operational facts in market tables. Market analytics must query the existing approved records.

### Operational classification rules

| Existing document data | Analytics treatment |
|---|---|
| Approved receipt | Supply inflow and purchase-cost history |
| Approved sale (`kind='issue'`, `document_type='sale'`) | Commercial sales and revenue |
| Approved standard issue | Non-sales consumption/distribution; never revenue |
| Approved customer return (`kind='return_in'`) | Reduce net sales and restore stock |
| Approved supplier return (`kind='return_out'`) | Reduce net received quantity/cost as appropriate |
| Draft, pending, rejected, cancelled | Exclude from realized performance |

The implementation must follow the actual return-line references and approved status. It must not infer sales from all outgoing stock movements.

## Module structure

1. Product performance — sales, issues, receipts, returns, current stock, turnover, expiry exposure, costs and margin.
2. Market demand — estimated demand by product, period, area and customer segment; lost/unfulfilled requests.
3. Competitors — competitor profiles, branches, matched products, dated price observations and availability observations.
4. Geographic coverage — demand, our fulfilled quantity, service gaps and presence by area.
5. Market share — volume share and value share, with an explicit market-size source and confidence level.
6. Growth opportunities — scored product/area opportunities and management decisions.
7. Procurement/import planning — supplier lead time, minimum order quantity, landed-cost assumptions and demand coverage.

## New relational entities

The companion SQL migration file defines these tables:

- `market_areas`: country/city/district/neighborhood hierarchy.
- `market_segments`: customer/market segments.
- `market_data_sources`: source, collection method and reliability.
- `product_market_profiles`: brand, manufacturer, country of origin, customs code and storage profile.
- `supplier_product_terms`: supplier-specific lead time, MOQ and quoted procurement terms.
- `competitors`, `competitor_branches`: competitor identity and geographic footprint.
- `competitor_products`: competitor catalogue item, optionally matched to an internal product.
- `competitor_price_observations`: dated, sourced, unit-normalized competitor price records.
- `competitor_availability_observations`: dated availability observations.
- `market_demand_observations`: demand estimates/observations by product, area, segment and period.
- `unfulfilled_demand`: real customer requests that the institution could not fulfil.
- `market_size_estimates`: sourced estimates of total market volume and value.
- `growth_opportunities`, `market_decisions`: opportunities and management decisions.

Do not store calculated market share as an independently editable fact. Calculate it from approved internal sales and a dated market-size estimate; an optional future cache must be rebuildable.

## Relationship overview

```mermaid
erDiagram
  PRODUCTS ||--o| PRODUCT_MARKET_PROFILES : describes
  PRODUCTS ||--o{ SUPPLIER_PRODUCT_TERMS : sourced_by
  SUPPLIERS ||--o{ SUPPLIER_PRODUCT_TERMS : quotes
  COMPETITORS ||--o{ COMPETITOR_BRANCHES : operates
  MARKET_AREAS ||--o{ COMPETITOR_BRANCHES : locates
  COMPETITORS ||--o{ COMPETITOR_PRODUCTS : offers
  PRODUCTS o|--o{ COMPETITOR_PRODUCTS : matches
  COMPETITOR_PRODUCTS ||--o{ COMPETITOR_PRICE_OBSERVATIONS : priced_by
  COMPETITOR_PRODUCTS ||--o{ COMPETITOR_AVAILABILITY_OBSERVATIONS : availability
  MARKET_DATA_SOURCES o|--o{ COMPETITOR_PRICE_OBSERVATIONS : supports
  MARKET_DATA_SOURCES o|--o{ COMPETITOR_AVAILABILITY_OBSERVATIONS : supports
  PRODUCTS o|--o{ MARKET_DEMAND_OBSERVATIONS : demanded
  MARKET_AREAS ||--o{ MARKET_DEMAND_OBSERVATIONS : located
  MARKET_SEGMENTS o|--o{ MARKET_DEMAND_OBSERVATIONS : segmented
  MARKET_DATA_SOURCES o|--o{ MARKET_DEMAND_OBSERVATIONS : supports
  PRODUCTS ||--o{ MARKET_SIZE_ESTIMATES : measured
  MARKET_AREAS ||--o{ MARKET_SIZE_ESTIMATES : measured_in
  MARKET_DATA_SOURCES o|--o{ MARKET_SIZE_ESTIMATES : supports
  PRODUCTS o|--o{ UNFULFILLED_DEMAND : requested
  MARKET_AREAS o|--o{ UNFULFILLED_DEMAND : occurs_in
  COMPETITORS o|--o{ UNFULFILLED_DEMAND : alternative
  PRODUCTS o|--o{ GROWTH_OPPORTUNITIES : opportunity_for
  MARKET_AREAS o|--o{ GROWTH_OPPORTUNITIES : opportunity_in
  GROWTH_OPPORTUNITIES ||--o{ MARKET_DECISIONS : decided_by
```

## Metric definitions

All quantity comparisons must first normalize to the internal product's base unit. Comparisons must use the same product, geographic area, and time period.

- Net sold quantity = approved sale line quantities minus approved customer-return quantities linked to those sale lines.
- Net sales value = approved sale line value minus the value of approved customer returns, using the original line price snapshot.
- Volume market share (%) = net sold base quantity / estimated total market sold base quantity × 100.
- Value market share (%) = net sales value / estimated total market sales value × 100, only when currencies and tax treatment are comparable.
- Demand fulfilment (%) = our net fulfilled demand quantity / estimated total demand quantity × 100. Display the numerator and denominator; do not silently cap values above 100%.
- Recorded unmet requests = sum of verified unfulfilled customer requests. This is distinct from estimated total market demand minus our sales.
- Competitive price index = our comparable selling price / competitor comparable selling price × 100. Compare only equivalent product specifications and normalized units.
- Stock cover days = available non-expired stock / average daily net demand. If the demand window has no activity, show “insufficient history”, not infinity or zero-demand certainty.
- Reorder point = average daily demand × supplier lead time days + safety stock. Lead time and safety stock must be visible assumptions.

## Data quality and governance

- Every external observation must record its source, observation date, collection method and confidence/reliability.
- Competitor price and availability observations are time-stamped history; never overwrite old observations.
- Keep observed, surveyed and estimated demand distinguishable.
- Never compare different pack sizes without a verified conversion factor.
- Keep currencies and tax inclusion explicit for price/value comparisons.
- A market-size estimate is not a fact unless its source and estimation method are recorded.
- No market recommendation should trigger a purchase automatically.
- Import decisions must consider expected demand, supplier lead time, MOQ, landed cost, gross margin, expiry risk, cash requirements and current stock.
- Competitor confidential data must use the existing explicit `competitor_confidential_view` permission. Admin/Super Admin must not receive this permission implicitly. Do not expose confidential fields until authenticated permission enforcement is active.

## Implementation sequence

1. Add the schema as a versioned SQLite migration; preserve existing WMS data.
2. Add repository methods for market master data and observations.
3. Add analytics queries over approved WMS documents and market estimates.
4. Add explicit permission checks for market and confidential competitor access.
5. Add Arabic, English and French screens.
6. Add unit tests for return-aware sales, stock/issue separation, unit normalization, market share, coverage, price comparisons and permission denial.
7. Run Flutter analyze/tests and Android release build; inspect the generated APK and test on a physical Android device.

## Current implementation status

Implemented on `feature/product-market-analytics`:

- Version 11 SQLite migration creates the market intelligence tables on new installs and upgrades existing version 10 databases.
- Repository methods capture competitor catalog/price/availability, demand observations, unmet requests, market-size estimates, supplier lead-time/MOQ terms, product origin/manufacturer metadata, opportunities and decisions.
- Product performance queries reuse approved WMS documents and distinguish sales from standard issues; customer returns linked to original sales reduce net sales.
- Market analytics repository methods require explicit `market.analytics.view`, `market.demand.manage`, `market.competitors.manage`, or `market.decisions.manage` permissions. Confidential competitor records additionally require the existing `competitor_confidential_view` permission.
- Pure metric functions and unit tests cover market share, demand coverage, comparable price index, stock cover, reorder point and gross margin.

Implemented on the feature branch: a multilingual market intelligence screen is connected to the authenticated user ID and explicit `market.analytics.view` permission. It provides approved product performance, competitor registration, comparable product/price capture and history, market-area setup, demand observations, unfulfilled-demand capture, market-size estimates with volume/value share calculation, and growth-opportunity entry. Confidential competitor rows and prices remain filtered unless `competitor_confidential_view` is explicitly granted.

The competitor workspace also now supports branch registration, branch-linked price observations, and dated availability observations (available, low stock, out of stock, unknown) with confidence and notes. Branch selection is constrained to the selected competitor, and the repository independently rejects cross-competitor branch references.

Implemented on the feature branch: database version 13 adds landed-cost scenario, item and charge tables. Repository methods save multi-product scenarios, allocate charges by value, weight, volume, quantity or equal share, and calculate landed cost per base unit. This is planning-only and does not post stock or balances.\n\nStill outstanding: a complete decision/approval workflow, geographic coverage visualization, immutable supplier quote history, automated SQLite migration/repository/widget tests, and Android CI/device verification. Availability is a dated field observation, not a live competitor stock feed. No APK or production readiness is claimed at this stage.
