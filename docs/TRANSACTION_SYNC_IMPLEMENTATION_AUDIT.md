# Transaction-Based Device Synchronization — Implementation Audit

## Target
- Repository: Naeemalis/Warehouse-management-
- Branch: feature/wms-three-device-sync
- Model: one shared warehouse, three concurrently operating Android devices, offline-first SQLite, one central authority, bidirectional transaction synchronization when a network path is available.
- Transport: existing local HTTP gateway over hotspot, Wi-Fi/LAN, or internet; no VPN requirement.

## Verified current state
- WMS database schema version is 30.
- `device_sync_schema.dart` currently creates the `sync_devices` registry and the `devices.manage` permission.
- `device_sync_service.dart` currently supports pairing, device approval/revocation, status checks, and transfer of verified SQLite backup archives.
- Received backup archives are deliberately stored separately; they are not merged into the live database.
- There is no transaction journal, transaction push/pull endpoint, acknowledgement cursor, or conflict-resolution workflow in the inspected device sync service.

## Why generic row replication is unsafe
The business schema spans interdependent records. A posted receipt/issue/return can affect a document header, document lines, stock movements, batch allocations, approval history, audit history, party balances, cashbox/accounting entries, and related HR or operational records. Other modules have their own parent/child structures (stocktakes, opening stock, payroll, manufacturing, supply planning, and accounting journals).

Many existing tables use local `INTEGER PRIMARY KEY AUTOINCREMENT` identifiers and foreign keys. Two offline devices can independently create the same integer ID for unrelated entities. Copying rows or replaying table changes without a global identity and foreign-key remapping strategy can silently connect a child row to the wrong parent. Full-database merge is therefore prohibited.

## Required transaction protocol
1. Every locally committed business operation must produce one immutable transaction envelope with a globally unique transaction UUID, origin device ID, local sequence, schema/protocol version, actor, creation timestamp, transaction type, and complete payload.
2. The business mutation and its outbox envelope must be committed atomically in the same SQLite transaction. A failed business mutation must not leave an outbox event; a failed outbox insert must roll back the business mutation.
3. A document operation is an atomic business package, not independent table-row events. The envelope must preserve header, lines, stock effects, batch allocations, approval/audit data, and financial side effects appropriate to that operation.
4. The central device authenticates the origin, enforces idempotency by transaction UUID, validates schema and business invariants, and records an explicit accepted/conflict/rejected result with a reason.
5. The central device assigns an ordered central sequence to accepted transactions and exposes pull pages/cursors. Each peer persists received transactions and acknowledgements so interrupted transfers can safely retry.
6. Deletions require tombstones; retries require idempotent application; every transaction must have a durable status and diagnostic record.
7. A peer must never replace its live database with another device's backup archive.

## Identity and migration prerequisite
Before enabling business transaction replication, introduce a stable cross-device identity for synchronized entities and a safe mapping from each device's existing integer primary keys to those identities. Foreign-key references must resolve through the same mapping. This must be introduced with additive migrations and backfilled for existing rows without changing current business IDs or breaking installed databases.

A practical compatibility approach is to add a globally unique `sync_uid` to eligible entities and maintain a mapping table keyed by (entity type, origin device, local ID). The final design must be validated against every synchronized table and its foreign keys before any replay endpoint is enabled. Do not assume every table is a business entity: local preferences, sessions, device secrets, and purely local UI state must not replicate.

## Conflict policy
Offline peers cannot know about another peer's unreceived issue or stock adjustment. The central authority must detect resulting negative-stock, stale-reference, duplicate-document, and financial-ledger conflicts when transactions arrive. It must not silently discard a transaction or report it as accepted when its effects were not applied. Conflicted operations remain visible and require a defined business resolution path.

## Safe implementation sequence
- Phase A — schema inventory and identity mapping design, including all business tables and foreign keys.
- Phase B — additive migration for device identity, transaction journal, outbox, inbox, acknowledgements, central sequence, tombstones, and conflict records.
- Phase C — transaction capture for one bounded vertical slice (document workflow) with atomic outbox writes and tests.
- Phase D — authenticated push/pull protocol with retries, idempotency, cursors, and central acceptance.
- Phase E — expand capture to payments/cashbox/accounting, stocktake/opening stock, HR/payroll, and other modules in dependency order.
- Phase F — three-device integration tests, including offline concurrency, duplicate delivery, interrupted upload, stale references, conflict recovery, and upgrade from existing version-30 databases.

## Non-regression requirements
- Preserve the one-warehouse model and allow all three devices to work concurrently offline.
- Do not change existing stock, invoice, HR, accounting, or reporting behavior as a side effect of introducing synchronization.
- Do not merge backup archives into the live database.
- Do not claim synchronization is complete until push, pull, idempotency, acknowledgement, conflict handling, and three-device integration tests pass.
