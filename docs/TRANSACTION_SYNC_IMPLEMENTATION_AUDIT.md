# Android + Windows Offline Replication — Implementation Audit

## Required product behavior

- One warehouse shared by Android and Windows installations of the existing NaeemSoft-WMS application.
- Every installation owns a complete local SQLite database and can continue working offline.
- Sales, receipts, issues, returns, cashbox operations, stock movements, master-data changes, and related records must synchronize between all approved devices.
- Each operation retains its originating device, employee, timestamp, and immutable operation identity.
- Synchronization is bidirectional and resumable; retries must never duplicate a business operation.
- The transport uses the existing secured local gateway on port 8787 only. LAN, Wi-Fi, and phone hotspot are local transport paths. Internet/SIM requires a separately deployed secure relay and must not be represented as working without it.
- Windows is a first-class peer, not a separate synchronization product or a special one-way backup client.

## Verified platform foundation

- `WmsDatabase.initializePlatformDatabase()` initializes `sqflite_common_ffi` on Windows.
- `WmsDatabase.databaseDirectoryPath()` stores the Windows database under the current user's AppData in `NaeemSoft/WMS/database`.
- `main.dart` calls platform database initialization before opening the database.
- The inspected host-runtime branch uses schema version 53 and creates both transaction-sync protocol tables and replica-change-log tables.
- The secured device service binds the host gateway to port 8787 and uses TLS certificate pinning for paired clients.

## Verified synchronization functionality and limitations

- Device pairing, approval/revocation, host-issued employee sessions, catalog/party/document/inventory snapshots, and selected remote product/document-draft operations exist in the inspected branch.
- A generic SQLite row-change feed is installed using triggers for many tables, with selected authentication and protocol tables excluded.
- A replica pull/apply/acknowledgement path exists.
- Transaction protocol tables exist: entity identity mapping, outbox, inbox, peer cursors, tombstones, conflicts, command receipts, and authority-lease foundations.
- The existence of these tables does **not** prove that all business operations are captured atomically into transaction envelopes or that all table relationships are safely replicated.
- The inspected service still contains an explicit guard stating that complete host-backed business repositories are not implemented.
- The existing generic row-replication path must not be treated as the final synchronization protocol for the whole business database.

## Critical correctness risks to resolve before enabling unrestricted replication

1. Existing business tables use local integer primary keys and interdependent foreign keys. Two offline devices can create unrelated rows with the same integer ID.
2. Replaying individual row changes can apply child rows before parents or attach a child to an unrelated local parent.
3. A document is one business operation: header, lines, stock movements, FIFO allocations, approvals, audit trail, party balance, and financial/cashbox effects must be committed and synchronized as one atomic package.
4. Cashbox and inventory conflicts cannot be solved by last-write-wins. Conflicts such as two offline sales of the last unit must remain visible and enter an explicit reconciliation workflow.
5. Acknowledgements must only advance after the receiving peer has durably applied the complete operation.
6. Schema upgrades must run on both Android and Windows without replacing either device's live database or losing locally created work.
7. Credentials, password hashes, device secrets, and local session state must never be copied through the ordinary business-data feed.

## Required implementation sequence

### Phase A — schema and identity inventory
- Enumerate every synchronized business table, primary key, foreign key, parent/child dependency, and module ownership.
- Define stable cross-device identities and additive backfill/mapping for existing records.
- Explicitly classify local-only tables versus shared business tables.

### Phase B — atomic operation capture
- Introduce a transaction envelope with globally unique operation UID, origin device, local sequence, actor, timestamp, schema/protocol version, operation type, and complete payload.
- Write the business mutation and outbox envelope in the same SQLite transaction.
- Start with one complete document workflow and its stock/FIFO/audit/financial side effects; do not enable partial row replay as a substitute.

### Phase C — authenticated push/pull
- Add push, pull, durable acknowledgement, idempotency, retry, and cursor handling on port 8787.
- Validate every received operation against current schema and business invariants.
- Persist accepted, conflicted, and rejected outcomes with diagnostic details.

### Phase D — module coverage
- Extend operation capture in dependency order to payments/cashbox/accounting, returns/reversals, master data, stocktakes/opening stock, and remaining modules.
- Keep employee authentication and device credentials host-issued and separate from business replication.

### Phase E — Android + Windows integration tests
- Run the same test suite against Android SQLite and Windows FFI SQLite.
- Test three peers with concurrent offline sales/receipts/issues, duplicate delivery, interrupted transfers, restart recovery, stale references, schema upgrades, and conflict resolution.
- Verify that every device converges to the same accepted business ledger without dropping or duplicating operations.

## Release gate

Do not label synchronization complete, generate a release build, or replace an existing user's database until:
- all supported business operations are captured atomically;
- identity and foreign-key mapping are verified;
- push/pull/ack/idempotency/retry/conflict handling pass;
- Android and Windows integration tests pass; and
- the existing application workflows remain regression-free.

This audit records the current implementation boundary. It does not claim that the full replication feature is already implemented.


## Work added on `feature/android-windows-transaction-sync-v1`

- Added `SyncTransactionEnvelope`, a versioned operation envelope with validation and JSON codec.
- Added `SyncTransactionOutbox` to append durable pending envelopes inside a caller-owned SQLite transaction, read pending envelopes in local sequence order, and mark a delivered operation accepted only after a central sequence is supplied.
- Added codec and validation unit tests.
- The outbox table already exists in the current database schema; this change uses its existing columns and does not alter or replace user data.

## Current implementation status

This is a tested-by-design foundation, not a completed synchronization rollout. The outbox is not yet called by the document, payment, stocktake, return, reversal, and cashbox workflows. No push endpoint or cross-peer apply pipeline has been enabled by this change. Those integrations remain release-blocking until stable identities and foreign-key remapping are implemented for each operation aggregate and verified on Android and Windows.


## Additional identity-mapping work on this branch

- Added `SyncEntityIdentityStore` for the existing `sync_entity_identity` table.
- It creates/reuses stable UIDs for the tuple (entity type, origin device, local ID), resolves local IDs by stable UID, and binds host-issued central IDs without silent rebinding or same-entity collisions.
- Mutations require the caller's SQLite transaction; the store does not change business tables or local primary keys.
- Added SQLite FFI tests for idempotent identity creation, immutable mapping, UID lookup, and central-ID collision/rebinding rejection.
- These helpers are not yet wired into document, line, stock, cashbox, payment, or accounting repositories. Existing rows have not been backfilled by this change.

## CI coverage

- Added this feature branch to Android push CI and the current PR base branch to Android pull-request CI.
- Added this feature branch to Windows compatibility push CI and the current PR base branch to Windows pull-request CI.
- A workflow being configured is not a passing build. Record only completed GitHub Actions results as validation evidence.


## Document aggregate capture — first wired operation

- Added a portable document aggregate snapshot builder. It exports document headers, lines, expiry splits, stock movements, FIFO batches/allocations, and approval history using stable UIDs/business keys instead of local SQLite integer foreign keys.
- The builder reuses an existing local row identity (including identities originally created by another device) and rejects ambiguous local-to-sync mappings.
- Wired the connected-device `POST /v1/documents/drafts` host handler to build the snapshot and enqueue `document.draft_created` in the same SQLite transaction as the draft and idempotency receipt.
- If snapshot construction or outbox insertion fails, the host transaction rolls back the draft; a committed remote draft therefore cannot be missing its outbox record.
- Added FFI tests for portable UID export and preservation of an existing origin identity.

### Scope boundary

This is not yet offline local document creation on a disconnected phone, and it is not yet delivery/application of outbox events on peers. The current remote-draft UI still requires the host. Document submission/approval, payments, cashbox, accounting, and cross-device apply remain unconnected. Do not describe the system as bidirectional/offline synchronized until those paths and their end-to-end tests are complete.


## Local document lifecycle capture

- The existing SQLite repository now enqueues document aggregate snapshots atomically for local receipt/issue/sale draft creation, return drafts, submission, rejection, and approval.
- Approval snapshots are generated after stock movements, FIFO allocations, and receipt batches have been created, but before the business transaction commits. Any snapshot/outbox failure rolls the entire approval back.
- The origin device ID comes from the existing Ed25519 device identity in secure storage. Actor identity is recorded by username rather than exporting a device-local user integer.
- These are durable local outbox records. The sender/pull receiver and remote aggregate applier are still not implemented; recording an operation does not yet make another device receive it.


## Legacy identity bootstrap gate

A local integer ID from an older database is not enough to prove that the same document row on another device is the same entity. If a legacy document has no identity mapping, the snapshot builder can create a first-seen local UID; two devices must not independently bootstrap separate copies of the same legacy document and assume those UIDs match. Before legacy document history is replicated, the host must establish canonical identities and distribute the mapping as part of the initial baseline. New transactions created independently on different devices receive distinct origin-scoped identities.
