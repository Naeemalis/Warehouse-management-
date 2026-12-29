# Shared Product Catalog Synchronization Contract

## Goal
Every approved warehouse product is visible on every paired Android and Windows device. The catalog includes the product master record, active units and conversion factors, sale prices, purchase-unit designation, aliases, and product code/barcode. Product visibility is shared; create, edit, approve, deactivate, and delete permissions remain governed by the existing user/role policy.

## Data ownership and identity
- The primary warehouse authority assigns a stable synchronization identity to each product and each product unit. Existing local integer IDs remain unchanged.
- Never assume that equal SQLite integer IDs on different devices identify the same product.
- A product unit is identified by its product synchronization identity plus a stable unit identity; its local product_id/unit id must be mapped on receipt.
- Product code is a business lookup value, not the sole synchronization identity. It may be absent and may be changed under authorized workflows.
- Product aliases and unit definitions travel with the product as one validated catalog aggregate.

## Visibility rules
- Only products with approval_status='approved' and is_active=1 are published to the shared catalog.
- Pending or rejected products remain local to the originating workflow until approved by an authorized user.
- Deactivation/removal is represented by an authorized catalog tombstone/status change; do not physically delete products referenced by historical documents.
- A newly approved or edited product becomes visible to all peers after the authority accepts and sequences the catalog change.

## Stock and commercial data boundaries
- Product metadata synchronization does not overwrite stock balances.
- Available stock is derived from accepted stock movements, allocations, returns, adjustments, and approved opening stock. Do not replicate a cached stock number as an authoritative product field.
- Product purchase/sale prices and unit conversion definitions are catalog data. Historical invoice line snapshots remain immutable and are not rewritten when catalog prices or units change.
- Product master synchronization must not copy whole SQLite rows or raw local foreign-key IDs between devices.

## Transport and delivery requirements
- Catalog changes use the same authenticated, encrypted, idempotent push/pull protocol as commercial transactions.
- The host assigns a monotonically increasing central sequence. Peers persist cursors and apply each accepted catalog event once.
- Retry of the same event UID and identical payload returns the prior result; reuse with different content is rejected.
- Interrupted downloads resume from the last committed sequence. A full catalog snapshot is allowed only as a bootstrap/recovery mechanism and must be applied transactionally with identity mapping.
- The current backup-upload endpoint is not a catalog synchronization endpoint and must never be used to merge backup archives into a live database.
- The active host gateway uses pinned HTTPS. The read-only `/v1/catalog/snapshot` route now requires both an approved device bearer token and a valid host employee session. This is a protected bootstrap snapshot only; it does not yet implement incremental catalog events, cursor acknowledgements, idempotent application, or a remote repository/UI. Do not treat it as complete catalog synchronization.

## Acceptance tests
1. An approved product created on the authority appears on every paired peer with the same sync identity, code, name, category, tracking mode, and units.
2. Unit factors, sale prices, purchase-unit flags, and aliases survive push/pull and restart.
3. A pending or rejected product is not published; approval publishes it without creating a duplicate.
4. An authorized edit propagates; an unauthorized edit is rejected.
5. Same-event retry is idempotent; changed-payload UID reuse is rejected.
6. Different local integer IDs map to the same synchronized product without corrupting document-line references.
7. Product deactivation is propagated without deleting historical invoice references.
8. Catalog bootstrap and incremental updates do not alter stock movements, batches, cashbox, invoices, or historical snapshots.
9. Android and Windows clients can consume the same catalog protocol without changing existing offline product entry and sales workflows.
10. A paired client can view and search the host catalog after employee authentication; invalid/expired employee sessions are rejected and no product data is imported into a local business database.
