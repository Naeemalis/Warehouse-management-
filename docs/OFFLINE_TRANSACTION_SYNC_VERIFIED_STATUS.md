# Offline Transaction Synchronization: Verified Implementation State

Branch: `feature/android-windows-transaction-sync-v1`
Repository: `Naeemalis/Warehouse-management-`

## Verified facts

- The app uses a local SQLite database on Android and Windows.
- `SyncTransactionEnvelope` and `SyncTransactionOutbox` provide an envelope and durable outbox API.
- `DocumentTransactionSnapshotBuilder` builds a portable document aggregate containing document lines, expiry splits, stock movements, FIFO allocations, and approval history.
- The local SQLite repository also captures document lifecycle operations atomically: receipt/issue/sale draft creation, return draft creation, submission, rejection, and approval. The capture helper builds the aggregate and enqueues it inside the same business transaction. Approval capture occurs after stock/FIFO posting. The connected-device remote-draft handler has a separate atomic capture path.
- `createRemoteDocumentDraft` sends a draft to the host. It is a separate remote workflow; local repository draft creation is also captured to the outbox.
- `syncReplicaFromHost` and `acknowledgeReplicaChanges` both call `_requireHostBackedBusinessRepositories`, which currently throws. The client replica pull is therefore deliberately disabled.
- The host exposes `GET /v1/replica/changes` and `POST /v1/replica/ack`. These endpoints are not a transaction-envelope push/apply protocol.
- `transaction_sync_schema.dart` creates inbox/outbox/identity/cursor/conflict tables.
- Added authenticated `POST /v1/transactions/push` on the existing TLS listener at port 8787. It validates the approved device token, active host employee session, origin-device match, actor username, schema version, and an explicit operation-type allowlist.
- The host durably stores a received envelope in `sync_transaction_inbox` with a payload hash. Duplicate delivery with the same UID and hash is idempotent; reusing a UID with different content returns a conflict.
- Added a host/peer business applier for `payment.customer_recorded` and `payment.supplier_recorded`. It resolves the party by stable `sync_uid`, validates the active actor, inserts the payment and stable payment identity, relies on the existing cashbox trigger for cash methods only, and marks the inbox row accepted with the host-assigned central sequence in the same SQLite transaction. Missing parties remain received and are not posted.
- Added host and peer application for `document.draft_created`: it resolves supplier/customer, creator, stock location, product, unit, and referenced document-line dependencies by stable identities, then inserts the draft header, lines, and expiry splits with identity mappings in the same transaction. Missing product/unit/reference dependencies throw and roll back the entire draft, leaving the inbox row `received`. Draft application does not post stock movements.
- The sender marks its local outbox row accepted only when the host returns `applied: true` and a central sequence. Supported document draft, submission, rejection, delivery, approval, reversal, and cancellation events have host/peer business appliers; their CI and end-to-end validation remain pending.
- Added `GET /v1/transactions/changes` and `POST /v1/transactions/ack` with authenticated per-device cursors. The client pull path applies accepted customer/supplier payment and supported document draft/submission/rejection/delivery/approval/reversal/cancellation envelopes locally and acknowledges only after the local transaction commits. Origin-device echoes are recorded as already committed rather than replaying the same operation. Missing document dependencies keep the cursor unacknowledged.
- The host publishes its own locally recorded customer/supplier payments and supported local document draft/submission/rejection/delivery/approval/reversal/cancellation events into the central feed without replaying their existing business mutations.
- Added client `pushPendingTransactionsToHost`, `syncAcceptedTransactionsFromHost`, and `synchronizeTransactionsNow` service methods, plus outbox in-flight attempt tracking. Lost responses are retryable. A host HTTP 202 can mean `received` or `accepted`: only an `accepted` response with `applied: true` and a central sequence marks the local outbox accepted. Unapplied document envelopes remain in-flight.
- Important: customer/supplier payments and document draft/submission/rejection/delivery/approval/reversal/cancellation events now have host/peer application paths. Approval replication inserts stock movements, stable FIFO batches and allocations, approval history, and preserves receipt stock location; outgoing quantities are checked against locally available batch balances, and return/reversal allocations are checked against original batch allocations. Reversal documents are applied before the source invoice is marked cancelled. Submission/rejection/delivery use a separate lifecycle applier with stable approval-history identities. Opening-stock approval now emits an atomic standard receipt draft event followed by its approval event, with the commercial stock location preserved. Manual cashbox deposits/expenses and the opening cashbox balance now write local data and outbox events in the same SQLite transaction; the cashbox screen uses these operations, and host/peer appliers apply them idempotently. SQLite tests cover receipt approval/FIFO batch creation, warehouse-owned receipt application, receipt reversal/cancellation ordering, manual expense idempotency, and opening balance replication. These are implementation and test additions only; completed CI and real-device end-to-end validation are still pending. Payroll, other HR financial events, accounting journals/opening balances beyond the cashbox seed, and stocktake adjustments remain unapplied. The device connection screen's existing sync button is wired to `synchronizeTransactionsNow()` and reports accepted/waiting/conflict/applied/blocked counts. This is a user-triggered sync pass only; no automatic lifecycle/background scheduler has been added.

## Non-negotiable safety constraints

1. Do not copy raw SQLite rows between devices. Local integer primary keys are not portable.
2. Do not acknowledge an outbox transaction until the host has durably accepted it and the receiving side can recover its result idempotently.
3. Do not call an inbox record "accepted" merely because its JSON was received. Distinguish received, validated, applied, and published states.
4. Do not publish a document aggregate before all referenced products, units, parties, locations, referenced documents, batches, and users can be resolved by stable identities or explicit business keys.
5. Do not apply stock movements twice. Preserve original movement and FIFO allocation identities and enforce transaction UID idempotency.
6. Do not claim real-time prevention of overselling while devices are disconnected. Define an explicit conflict policy for concurrent offline stock consumption.
7. Keep the existing database and business screens. Schema changes must be additive and migrated; never replace a user's database.

## Required implementation sequence

### Phase A — local capture (partially implemented)

- Implemented atomic document aggregate capture for receipt/issue/sale draft creation, return drafts, submission, rejection, and approval.
- The aggregate includes document header, lines, expiry splits, stock movements, FIFO allocations, and approval history. Stable UIDs/business keys replace local integer foreign keys in the exported payload. Document application is still pending.
- Added tests for aggregate identity export and stable identity reuse.
- Added outbox tests for atomic rollback, local sequence ordering, pending retrieval, and one-time acceptance state changes.
- Added after the original audit: customer and supplier payment capture. Each payment now receives a stable synchronization identity and a portable payload containing the party UID, amount, payment date/method, reference, notes, and actor. The outbox insert occurs in the same SQLite transaction as the payment and audit row. Cash payments continue to generate their cashbox row through the existing SQLite trigger on the receiving database; this has not yet been verified end-to-end.
- Added delivery confirmation capture: the delivered document aggregate is enqueued atomically with the delivery status update.
- Added cancellation capture: the stock-reversal document and the cancelled source document are both enqueued in the same transaction that records the reversal and cancellation.
- Still missing: independent cashbox movements/operating expenses, payroll and other HR financial events, accounting journals/opening balances, stocktake/opening-stock workflows, and other module operations. Document approval and reversal/cancellation now have implementation paths but still require CI and multi-device validation. Other transaction types remain received until their business appliers exist.

### Phase B — host acceptance

- Implemented authenticated HTTPS envelope receipt on the existing fixed port 8787. Durable receipt is distinct from application.
- Implemented host application for customer/supplier payments, including atomic cashbox trigger effects and central sequence assignment.
- Implemented host/peer application for portable document drafts, submission/rejection/delivery metadata transitions, approved document stock/FIFO snapshots, stock reversal documents, and cancellation gated on an accepted reversal. Stable movement, batch, allocation, and approval-history identities are preserved. Approval code includes local availability checks for outgoing FIFO allocations and source-line checks for returns/reversals.
- Still required: broader master-data and batch bootstrap for late-joining devices, payroll and remaining HR/accounting operations, stocktake adjustment replication, and UI/lifecycle integration for automatic synchronization. Manual cashbox movements/opening balance and opening-stock posting now use the shared transaction stream.
- Authenticate the enrolled device and host employee session.
- Validate envelope schema, origin identity, transaction UID, sequence, payload hash, actor identity, and supported operation type.
- Store the incoming envelope idempotently in the host inbox.
- Implement a business-operation applier. An inbox row is only "received" until all business effects are applied successfully in one database transaction.
- Return a stable receipt and central sequence only after durable application.

### Phase C — peer distribution

- Implemented accepted-payment feed retrieval and authenticated per-device acknowledgement on port 8787.
- Implemented client pull/apply for customer/supplier payments and supported document draft/submission/rejection/delivery/approval/reversal/cancellation events with host-assigned sequence preservation and retry-safe cursor advancement.
- Still required: document envelope application, broader master-data dependency replication, and distribution/application for all other business operations.
- Acknowledge only after successful local application; preserve conflicts for explicit resolution.

### Phase D — validation

- Unit and SQLite integration tests for duplicate delivery, lost response/retry, interrupted transactions, missing dependencies, conflicting identities, and FIFO integrity.
- Two-device and three-device tests on Android and Windows.
- Verify cashbox, receivables/payables, stock balances, audit identity, and document history after synchronization.
- Verify LAN, Wi-Fi, and hotspot connectivity using HTTPS pinning on port 8787.
- Produce APK and Windows build artifacts only after CI passes.

## Release gate

The feature must remain disabled for general use until Phases A–D are implemented and tested. A green pairing screen, a populated outbox table, or a successful HTTP response is not proof of complete warehouse synchronization.


## Latest verification update

- Local document lifecycle capture was confirmed by reviewing the actual repository diff in `lib/data/wms_database.dart`; the earlier statement that only the host remote-draft path was captured was incomplete and has been corrected here.
- Added `test/data/sync_transaction_outbox_test.dart` to exercise atomic business-write/outbox rollback, per-device sequence progression, pending retrieval, and one-time acceptance.
- Latest verified code commits in this continuation: `40b8502c29eb145c0de80eeb13061b607360d1c3` (customer/supplier payment capture), `cdc347193e94cef693fd38688fa5c6262947bd76` (delivery capture), and `6b7baf36dbf9c90fffd78d14441f811df751744b` (cancellation and reversal capture).
- Added durable host inbox receipt, retryable in-flight outbox tracking, and tests for idempotent duplicate receipt, payload substitution conflict, and the distinction between received and applied.
- Added host/peer customer/supplier payment application and tests for cashbox exactly-once behavior, non-cash behavior, duplicate application, missing-party dependency handling, and host-sequence preservation.
- Latest transport implementation commit: `aacbe2a90b16aa6ef5a45614db672a77c7c2516e` (preceded by inbox/outbox support `3bc60d081075e210dc2cd3a21a2290bca3eefc07` and tests `67b99392e5ee523221756030bf363a1e2ab1cf37`).
- Latest host payment applier commit: `56fe8b342935403a4fb73206bea4b71b82c7d214`; service integration commit: `5fe3fd88f3bfe5a68eb1e50d4cc0f491dcf69979`; applier tests: `a70aaf81f1c5e5fe6ddc94dee1e328cbe5220a59` and `cef645252d489f6cdc0e546c8f239d4536cec557`.
- Latest document-draft application commits: `2b635299b753c8ec4be1b426a311745b825fae82` (draft applier), `409a9e40d67690dbf923262c658a2022067f0ff0` (host/peer dispatch), `ed2d8279e7ea9e8c653e0daa4bdb64a881b5d12e` and `f209a50e89f3968d19dfff8d066b1c6c29a608c5` (dependency rollback and cursor safety), `4e1e215b949f5b2f5568dda1d328d8c47db23cc1` (draft application tests). CI is queued; these tests are not yet confirmed passing.
- Latest service orchestration commit: `d21cf56690511a88721fe6d4041b008ddda0fa73`; latest outbox ordering fix: `27efb22e362e8aff3724cec667be70ab32993d3f`; latest stable payment identity/applier repair: `3acbdf7eb26cac9e5a46958165ff5e6ef0e66a2f`; payment test fixture updates: `41d6d24c67da39ebf80ecdc0faa9416de0087f9b` and `19398e46978ef30479f7c9d40fff1ebcd9415762`.
- Wired the device connection screen's manual sync button to `synchronizeTransactionsNow()` and changed its result text to report accepted, waiting, conflict, applied, and blocked counts without claiming full warehouse synchronization. UI commits: `9411fe674aa106e2188a8be86088cb51a901fdf2` and `6edbe1f6ff4d98e80afd8fed4d92ae5f64016492`.
- The latest UI commit has no reported GitHub Actions run or commit status yet. Earlier Android/Windows jobs (`53031986317`, `53031986326`) remain queued; no green build is verified.
- GitHub Actions for the latest head were created for Android and Windows on both push and pull-request events: `53031932189`, `53031932270`, `53031942270`, `53031942371`. All four were still `queued` at the last check. No passing CI result, APK, or Windows build artifact is claimed.

- Earlier in this continuation, one generated approval patch failed source-integrity inspection and was reverted before validation. The later implementation was rebuilt as isolated lifecycle, approval/FIFO, and cancellation applier files, with host/peer dispatch and SQLite integration tests. The current branch includes these code paths, but no completed CI or physical-device result is claimed.
- Latest retained lifecycle commits: `1ea158eb2b2e7bb8193fc8d62b8a9958f6ba21f5` (isolated submission/rejection/delivery applier), `eb7760b74601ea210a9ecf63ad11d79cd16a73eb` (main applier dispatch), `cb75101f7479ccc24f11f37dc2bb442f91cc1f34` (host-local publication and host/peer dispatch), and `7ed6b7c3a93abd74d2bfbcf912e50b9e20166923` (submission/rejection SQLite test). These are code/test additions only; the current Android and Windows CI runs are queued, not passed.
- Latest approval/FIFO implementation commits: `4b4c00080ec6f76e2de5925b8d8b691f88db76a6` (approval applier), `d34b68ee0395c9af87400c8bdec0d0b0bfd7a3c8` (applier dispatch), `c1992d689e2585ebca3ee05b361558d59730c037` (host/peer approval routing), `a11de249fea981735eb4595ee6ebef01a6363fa8` (stock location preservation), `a0dbecf7b1d26d55ecf3b4c6eb0fba7c353aac3e` and `2d40b748c76f2e8e538de3d27eb13329b6a5ff9e` (FIFO return/product validation), and `f866453f79e80d7c248578e55205222f659a0b37` / `208d6fe83bd6c4fac5342beecc324a1d1bdc3417` (receipt approval integration test and stock-location fixture). These remain unverified until CI completes.
- Latest reversal/cancellation commits: `2168f17f893eccaaec6b993aca5d40f959cd34d3` (adjustment reversal stock/FIFO rules), `b4f6244da462748a493b060a41e5523a1ce5dc33` (portable reversal document creation and posting dispatch), `407aa1f0f32f8be0109c70a9abbbd120eb3b61f1` (cancellation applier gated on reversal), `918778a5c60c29246505b6a2cc3b5a177a124af3` (cancellation dispatch), `4c6502ebe406ea5e794539899d52b6b202f6d33e` (host/peer reversal/cancellation routing), and `bb691c5ae680bd7610900ccb1c77ff5037af8062` (receipt reversal/cancellation SQLite test). These paths are not yet validated by a completed CI run or physical devices.
- Opening-stock sync commits: `843038b41eea1aca9621a93fae3c8e7b7bd788bc` (public transaction-scoped document outbox bridge), `367b0d1c505cc7c99e6d17ef58841a24804ba747` (opening inventory now emits draft and approval events with commercial location), `d44f5371f46237d7d2e49d6dcee5b1d96de783e1` (warehouse-owned document apply), and `87fb067153e5906f09fe68a3e6f1872223db0599` (warehouse receipt test coverage). CI and real-device verification remain pending.
- Cashbox sync commits: `a99e0556ab8f3c3aa7a11e4bfaef4f06da92d18e` (atomic local capture for manual movements/opening balance), `227c24321d27e4d2101a47b1c53594d81c9a58da` (cashbox UI routed through capture), `b84d51b5e89ce1f5390a82125a3f03b36260f547` (host/peer business appliers), `ead5cb448ffc1c3c93208799d7f38f240b0d16af` (host/peer transaction allowlists), and `0ca37bfaed3a0e3d56ed3f85f179b612c687db7e` (SQLite tests). CI and real-device verification remain pending.

## Manufacturing synchronization gap — verified on current head

The manufacturing module is **not synchronized as a business aggregate** on this branch.

Verified from `lib/data/manufacturing_schema.dart`:
- Manufacturing BOMs and BOM lines are stored in `manufacturing_boms` and `manufacturing_bom_lines`.
- Orders, material links, assigned workers, additional costs, and losses are stored in `manufacturing_orders`, `manufacturing_order_materials`, `manufacturing_order_workers`, `manufacturing_order_costs`, and `manufacturing_order_losses`.
- Creating an order creates a production issue document, but the manufacturing order/BOM/material-link records themselves are not represented in the transaction envelope/outbox contract.
- Completing an order may create a production return and a manufacturing output receipt. Those document events can travel through the generic document stream, but that alone does not recreate or advance the related manufacturing order state on another device.
- The current generic approval applier updates document, stock movement, batch, allocation, and approval-history rows. It does not update manufacturing order status or synchronize BOM/order/team/cost/loss records.

Therefore, do not claim that manufacturing is synchronized merely because its linked stock documents synchronize.

### Required manufacturing implementation

1. Define stable synchronization identities for BOM, BOM line, manufacturing order, order material, worker assignment, cost, and loss records. Never export their local integer foreign keys as portable references.
2. Capture BOM create/update and manufacturing-order creation atomically with their outbox events.
3. Include the production issue/return/output document UIDs in the order aggregate and resolve them through the identity store.
4. Apply manufacturing aggregates dependency-first on host and peers, preserving order status transitions and actor/audit data.
5. Add integration tests for a complete production cycle: BOM → order → material issue approval → unused-material return (if any) → output receipt approval → completed order. Assert both stock/FIFO and manufacturing-order state on two independent SQLite databases.
6. Do not mark a remote order completed until the output receipt and all required stock allocations have applied successfully.

This is a verified gap assessment, not an implementation claim. The feature remains unreleased pending successful Android/Windows CI and multi-device validation.
