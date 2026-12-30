# Remote Warehouse Runtime — Architecture Decision

Branch: `feature/live-catalog-and-movement-sync`

## Accepted behavior

A paired client device is a full operational terminal. It must show the same WMS navigation and screens as the host. The authenticated employee's effective permissions govern every operation. The host owns the only authoritative warehouse database; a client must never create or query a local warehouse database.

## Verified current state

- `InstallationModeGate` renders `RemoteProductCatalogScreen` after host employee login. The rest of the client flow explicitly says stock, documents, and cashbox are unavailable.
- `WarehouseHome` and the app's first-run setup currently depend directly on `WmsDatabase.instance`. Opening `WarehouseHome` on a client would route reads to the client's SQLite file and is therefore prohibited.
- `DeviceSyncService` currently exposes host registration, device approval/status, employee login/session/logout, product catalog read, and remote product create/update/deactivate routes.
- Product writes validate approved device token, employee session, active user, password snapshot, and `products.manage`; they use an idempotency key and a SQLite transaction.
- `_requireHostBackedBusinessRepositories` deliberately blocks replica/catalog synchronization because full host-backed repositories do not exist. It must remain fail-closed until its replacement is complete.
- The database layer includes operational domains beyond products: parties, documents/returns, payments/statements, stock locations/batches/movements, accounting, stocktake, opening stock, manufacturing, HR, market analytics, and supply chain.

## Non-negotiable invariants

1. Host SQLite is the sole source of truth for warehouse business data.
2. Client UI must not instantiate, migrate, or query a local warehouse database.
3. Every host request validates the approved device credential and a live employee session bound to that device.
4. Every command checks its own permission on the host. Client-side visibility is presentation only, never authorization.
5. Mutations use bounded, validated domain commands; no arbitrary SQL, table names, or generic database execution endpoint.
6. Financial, stock, invoice, return, and audit effects are committed atomically on the host using existing domain rules.
7. Mutations carry an idempotency key; retries with the same key and same actor/request return the original result, while key reuse with a different request is rejected.
8. Client screens display host-backed loading, stale/offline, permission-denied, and operation-failure states explicitly.
9. No screen is declared operational merely because it renders. Read and write paths must be tested against the host database.

## Implementation sequence

### Stage A — Runtime boundary and inventory
- Keep the existing client gate closed to local warehouse navigation.
- Introduce an authenticated remote transport/repository boundary that owns TLS pinning, device token, employee session, bounded payloads, response validation, and idempotency.
- Inventory every screen's direct database calls and classify them as read, command, report, setup, or device administration.
- Define permission keys and command contracts per domain from the existing access-control schema.

### Stage B — Read-only operational domains
Implement host-backed reads first, in dependency order:
1. Session profile, company/currency settings, navigation permissions, and dashboard counters.
2. Products, units, categories, suppliers/customers, and stock availability/movement.
3. Documents, pending approvals, returns, and document details.
4. Cashbox, financial summaries, statements, and reports.
5. Stocktake, opening stock, manufacturing, HR, analytics, and supply-chain views.

### Stage C — Mutations
Implement allowlisted domain commands with host-side permission checks, transaction boundaries, idempotency, and audit attribution. Preserve existing approval/reversal/return and accounting rules; do not duplicate business logic in the client.

### Stage D — Full client shell
Provide a client-specific application composition that reuses the existing screen/navigation experience but injects remote repositories. Do not route a client through widgets that still call `WmsDatabase.instance` directly. Retain host-only controls (database lifecycle, backup ownership, user/role administration, device approval) according to their existing permissions.

### Stage E — Verification and release
- Unit-test authentication, permission resolution, validation, idempotency, and domain transactions.
- Integration-test host/client reads and writes against one host database.
- Verify that no client-side business database file is created or opened.
- Test two clients, revoked devices, expired sessions, lost connections/retries, concurrent writes, and primary-admin availability.
- Run formatter, analyzer, all tests, and supported platform builds before enabling each domain.

## Current delivery status

This document records the repository audit and accepted architecture only. It does not claim that full remote repositories, server endpoints, client screens, or integration tests have been implemented. The catalog-only client remains the safe current behavior until the domain services and client composition are delivered and verified.


## Progress update — first remote runtime read

Implemented on 2026-12-30:
- Added host endpoint `GET /v1/runtime/bootstrap`.
- The endpoint requires an approved device token and a valid, unexpired employee session bound to that device; it also checks the user's active status and password-hash snapshot.
- The response contains the authenticated employee profile, effective permission decisions (user override first, then role grant, otherwise denied), selected company/currency/language settings, and basic operational counters.
- Added `DeviceSyncService.fetchRemoteRuntimeBootstrap()` on the client. It uses the existing pinned-TLS client, sends both device and employee credentials, validates the response contract, clears an expired employee session, and does not open or write `WmsDatabase`.
- No local client database replication or direct SQL endpoint was introduced.

Not yet implemented:
- No screen consumes this bootstrap yet.
- The main dashboard, products, stock, documents, returns, cashbox, finance, statements, reports, manufacturing, HR, and other modules still require host-backed read repositories and domain commands.
- No claim is made that the paired client is now a full operational terminal.

Validation:
- GitHub Actions Android CI and Windows compatibility workflows were triggered by the commits. Their final conclusions must be checked before calling this stage validated.

## Progress update — permission-checked inventory read

Implemented after the runtime bootstrap:
- Added host endpoint `GET /v1/inventory/snapshot`.
- The endpoint requires an approved device credential and a valid employee session bound to that device.
- The host enforces the existing `stock.count` permission using the same precedence as access control: explicit user override, then role permission, otherwise denied. Primary-admin status does not bypass an explicit permission decision.
- The response contains only approved active products, stable `sync_uid` identities, product labels/base units, minimum stock, and current available quantity calculated from host stock movements and damaged-stock events.
- Added `DeviceSyncService.fetchRemoteInventorySnapshot()` using the existing pinned-TLS transport. It validates the response and never opens or writes a client-side warehouse database.

Still not delivered:
- No inventory screen consumes this endpoint yet.
- No stock movement history, batch/expiry availability, stocktake commands, or document workflows are exposed by this endpoint.
- The client remains catalog-only in its current UI until the remote screen/repository layer is completed and tested.

## Progress update — first paired-device inventory view

Added a read-only inventory tab to the paired-device workspace:
- The tab calls only `fetchRemoteInventorySnapshot()`; it does not use `WmsDatabase`.
- It displays host-backed available balances, base units, minimum stock, and below-minimum counts, with search and refresh.
- The host enforces `stock.count` for every inventory snapshot request. A denied request remains denied even if the client UI is manually opened.
- Product catalog and inventory balances are now the two remote read views exposed after employee login. Product writes remain governed by `products.manage`.

This is still not the full WMS workspace. Document workflows, approvals, returns, supplier/customer accounts, cashbox, finance, reports, stocktake, manufacturing, HR, and administration still require their own host-backed repositories and command APIs. The installation gate continues to block the local `WarehouseHome` path on paired devices.

## Progress update — read-only document history

Added a dedicated `documents.view` permission and migrated existing databases to install it (database schema version 52). The paired-device host API `GET /v1/documents/snapshot` now:
- Requires an approved paired-device credential and a live employee session bound to that device.
- Enforces the explicit user permission override before the role permission; missing permission is denied.
- Returns a bounded recent document list with line snapshots and approval history.
- Does not expose host-local document, line, product, or actor integer IDs in the response.
- Does not create, edit, submit, approve, cancel, or reverse documents.

The client now has a pinned-TLS reader and a read-only Documents tab alongside Products and Inventory. Document creation, approval, returns, delivery, and all financial effects remain host-only until their dedicated command contracts and business-rule tests are implemented.


## Progress update — host-only receipt/issue draft command

Implemented on 2026-12-30:
- Added `POST /v1/documents/drafts` on the host. It currently accepts only standard receipt drafts for an active supplier and standard issue drafts for an active customer; returns, transfers, sales-specific accounting, and other document types are intentionally excluded.
- The host verifies the approved device token, live employee session bound to that device, active user/password snapshot, and the specific `receipt.create` or `issue.create` permission. Primary-admin bypass follows the existing product-write policy.
- Product references use the host's stable `products.sync_uid`; unit names are resolved against active host product units. Party names must resolve to exactly one active supplier/customer, avoiding reliance on client-local SQLite IDs.
- Quantities, unit conversion factors, product snapshots, and issue prices are resolved/validated on the host. Receipt purchase prices are validated as positive integer minor units.
- Receipt expiry splits are validated and stored on the host. The endpoint creates only a `draft` document and lines; it does not submit, approve, create stock movements/batches, change balances, or post cash/accounting entries.
- Uses the existing per-device idempotency table and request fingerprint, and writes a host audit-log event in the same database transaction as the draft.
- Added `DeviceSyncService.createRemoteDocumentDraft()` using the existing pinned-TLS client, device credentials, employee session, and caller-supplied idempotency key. It validates the response and never opens or writes a local warehouse database. No client screen is connected yet, so this is an API/client-service foundation rather than a usable paired-device workflow.

Known scope/validation limits:
- Party selection currently uses an exact unique active name because supplier/customer tables do not yet have stable cross-device sync identifiers.
- The first command deliberately excludes issue-to-department flows and any return/transfer/manufacturing document types.
- Android and Windows CI for this commit must complete successfully before this endpoint is considered validated.
