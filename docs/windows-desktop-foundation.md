# Windows Desktop Foundation — Implementation Plan

## Product target

Add a Windows desktop application to NaeemSoft-WMS while preserving the existing Android application and its installed SQLite databases.

The customer's confirmed deployment is one Windows computer as the primary warehouse authority and three Android phones connected to it over the warehouse's local Wi-Fi network. Internet access is not required for normal in-warehouse operation.

## Non-regression rules

- Do not modify or replace the Android production branch.
- Do not change the Android SQLite database filename, schema version, or migration behavior as part of Windows bootstrapping.
- Do not copy a live SQLite database file over the network or merge database files.
- Do not claim transaction synchronization is implemented until the complete protocol and integration tests exist.
- Keep the Windows work isolated on `feature/windows-desktop-foundation`.
- Preserve existing invoices, stock movements, payment records, balances, users, and audit history.

## Verified starting point

- The project is Flutter and currently declares Android-oriented dependencies including `sqflite`, `mobile_scanner`, `workmanager`, `flutter_secure_storage`, `flutter_webrtc`, `printing`, and `srag_printer`.
- The current database opens through `sqflite` and uses schema version 45.
- The current device sync service contains a local HTTPS host/pairing and backup-transfer functionality.
- The transaction synchronization audit explicitly states that durable transaction push/pull, acknowledgement cursors, idempotent application, and conflict resolution are not yet implemented. Backup transfer is not live database synchronization.
- The repository currently has an Android CI workflow; a Windows build workflow and Windows runner configuration are not yet present on the inspected branch.

## Target topology

- Windows is the designated primary authority and hosts the central warehouse database plus a local-network API.
- Each Android phone retains its own local SQLite database and device identity.
- Phones communicate with Windows over the warehouse LAN using authenticated API requests.
- Secondary devices queue operations locally when disconnected. They must not report a queued operation as centrally accepted.
- The Windows authority validates and commits operations once, using idempotency keys and an auditable result.
- A returning connection resumes from durable cursors; it must not transfer or merge live SQLite files.
- If the Windows host is unavailable, phones may retain pending work, subject to the existing business rules and a clearly visible pending status. Do not introduce unsafe multi-writer failover.

## Implementation stages

### Stage 1 — Windows platform and build baseline
1. Generate the Flutter Windows runner on this branch.
2. Add a Windows CI workflow using a Windows runner.
3. Run dependency resolution and static analysis.
4. Identify unsupported plugins and isolate platform-specific behavior behind interfaces.

### Stage 2 — Windows database provider
1. Introduce a Windows SQLite implementation using a supported FFI-backed database factory.
2. Keep the Android database provider and migrations unchanged.
3. Verify schema creation, upgrade paths, foreign keys, transactions, and backup/restore on Windows.
4. Test with a copy of representative data; never use the customer's only live database for migration tests.

### Stage 3 — Desktop user experience and peripherals
1. Adapt layouts for resizable desktop windows, keyboard/mouse, and high-DPI screens.
2. Verify PDF generation and printing on Windows.
3. Provide a Windows-compatible barcode workflow; camera scanning must be capability-checked and must not block keyboard-wedge USB scanners.
4. Replace or isolate mobile-only background tasks and secure-storage behavior.

### Stage 4 — Windows primary LAN service
1. Implement an authenticated local-network API hosted by Windows.
2. Generate and protect device trust material automatically; do not require manual TLS certificate entry.
3. Support enrollment by QR/pairing code and explicit device revocation.
4. Bind the service to the warehouse LAN only and document Windows Firewall requirements.

### Stage 5 — Transaction synchronization
1. Complete schema inventory and cross-device identity mapping.
2. Add atomic transaction outbox/inbox, globally unique transaction IDs, idempotency receipts, central sequence/cursors, acknowledgements, and conflict records.
3. Implement one bounded document workflow end-to-end before expanding to payments/accounting and other modules.
4. Test duplicate delivery, retries, interrupted connections, offline edits, conflicting stock operations, and three-phone concurrency.
5. Never use last-write-wins for invoices, stock, cashbox, or accounting records.

### Stage 6 — Release validation
- Validate products, parties, invoices, receipts, issues, returns, payments, balances, reports, printing, backup, and restore.
- Test Windows restart, Wi-Fi interruption, phone restart, duplicate requests, and database recovery.
- Compare key business totals before and after migration using a controlled test copy.
- Publish Windows only after the Windows CI build and integration tests pass.

## Acceptance criteria

The Windows desktop application launches and stores data safely; all supported warehouse workflows pass on Windows; three Android phones enroll and connect over local Wi-Fi without internet; central operations are idempotent and auditable; offline pending operations reconcile safely; and no Android production behavior or customer data is lost.
