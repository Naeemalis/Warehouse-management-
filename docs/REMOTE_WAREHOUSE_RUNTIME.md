# Remote Warehouse Runtime — Architecture Decision

Branch: `feature/live-catalog-and-movement-sync`

## Accepted behavior

A paired client device is a full operational terminal. It must show the same WMS navigation and screens as the host. The authenticated employee's effective permissions govern every operation. The host owns the only authoritative warehouse database; a client must never create or query a local warehouse database.

## Employee identity across devices

- Employee identity belongs to the host's central `users` table, not to a physical phone or computer.
- The same active username/password may authenticate on any separately paired and approved device, including a second device used by the warehouse administrator.
- Each successful device login receives its own random host-issued session. The session is bound to that device; it does not replace or invalidate the same employee's session on another device.
- Device approval/revocation remains separate from employee identity. Revoking one device blocks that device without deleting the employee account or automatically revoking sessions on other approved devices.
- Manual acceptance test: approve two distinct devices, sign in to both with the same employee account, confirm both sessions restore independently, then revoke one device and verify the other remains authenticated.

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


## Status correction — receipt/issue draft command (2026-12-30)

The initial implementation attempt for `POST /v1/documents/drafts` and its client method was reverted after malformed code insertion. The current branch head does **not** contain this endpoint or `DeviceSyncService.createRemoteDocumentDraft()`. Earlier paragraphs describing that command as implemented are historical and must not be treated as available functionality.

Current supported paired-device document functionality remains read-only through `GET /v1/documents/snapshot` and `fetchRemoteDocumentsSnapshot()`. No remote receipt/issue draft creation, submission, approval, stock movement, cash posting, or accounting posting is currently available.

The restoration commit is `0577e0673934c1295cfb6f2463d9719eac281db0`. Android and Windows CI for that commit are still running; do not consider the restoration validated until both complete successfully.


## Progress update — host-backed customer and supplier lists (2026-12-30)

Implemented on `feature/live-catalog-and-movement-sync`:
- Added `GET /v1/parties/snapshot` for bounded, read-only customer or supplier lists.
- The host validates the approved device credential and a live employee session bound to that device on every request.
- The endpoint enforces `customer.view` or `supplier.view` server-side, honoring an explicit user override before the role permission; absent permission is denied.
- The response exposes stable party sync identifiers and display fields only; local integer database IDs are not exposed.
- Added a pinned-TLS client method and a paired-client screen with separate customer/supplier views and name/phone search.
- The paired-client gate still does not open the local warehouse database.

Not included in this delivery:
- Creating, editing, disabling, merging, or deleting customers/suppliers.
- Customer/supplier statements, payments, balances, and document-linked party operations.
- A complete full-WMS navigation shell or cross-device integration acceptance.

Validation remains pending until Android and Windows CI complete for the latest branch head. The UI and API are read-only for this stage.


## Progress update — full paired-device navigation shell (2026-12-31)

Implemented:
- Added `RemoteWarehouseWorkspace` and mounted it after successful host employee authentication.
- The paired device now exposes the WMS navigation areas: overview, products, inventory, documents, customers, suppliers, receiving/issuing, returns, cashbox, finance/accounting, reports, users/permissions, and settings.
- The overview uses the host runtime bootstrap counters and authenticated employee profile.
- Products, inventory, document history, and customer/supplier lists continue to use their existing host-backed read screens.
- Sections without host-backed repositories and command APIs are visible but explicitly marked as waiting for host-service integration. They do not fall back to `WmsDatabase.instance`.
- Removed the previous four-tab-only composition from the paired login workspace.

Limitations:
- This change expands navigation and the visible workspace; it does not implement missing host APIs for document creation/approval, returns, payments, cashbox, finance, reports, user administration, or settings.
- Do not describe those inactive sections as operational. Each requires permission-checked host reads and bounded domain commands before activation.

Validation:
- GitHub Actions must complete for the resulting branch head before this UI change is considered build-validated.

## Progress update — paired-device sales invoice history (2026-12-31)

Implemented:
- Added a dedicated Sales area to the paired-device navigation.
- The screen reads the existing host document snapshot and displays only customer sales invoices (kind=issue, document_type=sale).
- It supports invoice/customer search, refresh, invoice status, date, and line-item details.
- It does not open a client-side warehouse database or create a second sales data store.

Limitations:
- This delivery is read-only. Creating, editing, approving, reversing/cancelling sales invoices, recording customer payments, and updating cashbox/accounting are not enabled on paired devices.
- The screen currently consumes the bounded recent document snapshot (up to 200 records), then filters sales invoices on the client. A dedicated host-side sales query with its own permission and pagination is still required for complete sales history and scalable filtering.
- Do not describe sales operations as fully available until the host command APIs, permission checks, idempotency, stock/cash/accounting atomicity, and integration tests are implemented.


## Progress update — paired-device sales draft creation (2026-12-31)

Implemented on `feature/live-catalog-and-movement-sync`:
- The paired-device Sales screen now loads sales history, approved product/unit catalog, and active customers from host APIs.
- Added creation of a single-line sales invoice draft from the paired device.
- The host resolves the customer and product by stable sync UID, validates the active customer, approved product, active unit, and positive quantity, and takes the sale price from the host's active product-unit price. The client cannot submit an arbitrary sale price.
- The host stores the document as `kind='issue'`, `document_type='sale'`, `status='draft'`, with an `SAL-` document number. It does not post stock, cash, receivables, or accounting at draft creation.
- The command requires the existing host-side `issue.create` permission, approved device credential, and live employee session; it uses the existing idempotency table and audit log.
- No client-side WMS database is opened or written.

Not yet implemented:
- Multi-line cart, editing/submitting a draft, host-side approval/rejection commands, customer payment, cashbox posting, returns/reversals, and accounting integration are not enabled on the paired device.
- The host approval workflow must be verified for sales invoices before exposing approval from the client. Do not infer that draft creation posts a sale.

Validation:
- Android and Windows CI were triggered for the implementation commit. Their results must be checked before this stage is considered build-validated.


## Progress update — host-backed receipt and issue drafts (2026-12-31)

Implemented on `feature/host-authoritative-runtime-v1`:
- Added paired-device UI actions to create receipt and issue drafts from the existing Documents area.
- The client loads the product/unit catalog and the matching active supplier or customer list from the host.
- Draft commands use the existing `POST /v1/documents/drafts` host endpoint, approved device credential, employee session, server-side `receipt.create` or `issue.create` permission, and idempotency key. The client retries transient transport/response failures with the same key so a committed draft is not duplicated.
- Receipt drafts include the entered purchase price and can include one optional expiry-date split for the line. The host validates the date and split quantity.
- Issue draft price is resolved by the host from the selected active product unit; the client does not post a client-supplied price.
- Both operations remain drafts. They do not post stock, cash, receivables, payables, or accounting before the existing host approval workflow runs.
- The client still does not open or write a local WMS business database.

This supersedes the earlier statement that paired-device receipt/issue draft creation was not available. It does not enable draft editing, submission, approval/rejection, multi-line document entry, returns, payments, or accounting operations.

Validation:
- Android and Windows CI results for this branch commit must be checked before this change is considered build-validated.
