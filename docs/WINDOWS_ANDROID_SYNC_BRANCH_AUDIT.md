# Windows Desktop + Android Transaction Sync — Branch Audit

Date: 2026-12-27
Repository: Naeemalis/Warehouse-management-
Branch: feature/windows-desktop-foundation
Audited HEAD: cc306d4747801cd92ab115a9626a7978f135b253

## Verified Windows build

- GitHub Actions workflow: `.github/workflows/windows-compatibility.yml`.
- Run: 52128330730 (run 14), conclusion: success.
- The single job completed successfully: dependency resolution, Dart analysis, Flutter tests, Windows release build, and artifact upload.
- Artifact: `naeemsoft-wms-windows-release`, 102,473,967 bytes, not expired at audit time; expiry 2027-01-03.
- The artifact contains the Windows Release output and runner sources. This is not an installer/Setup.exe.
- CI success does not establish runtime validation on a physical Windows machine.

## Windows database foundation

- `sqflite_common_ffi` is installed and selected on Windows by `WmsDatabase.initializePlatformDatabase()`.
- Windows database path is under the current user's AppData: `NaeemSoft/WMS/database`.
- Android continues to use `getDatabasesPath()`.
- Current database version in `lib/data/wms_database.dart` is 45.
- The Windows integration test checks SQLite quick_check and basic insert/query/update/delete behavior. It does not prove restart persistence, backup restoration, or Android-to-Windows data exchange.

## Current device gateway behavior

The current `DeviceSyncService` HTTP gateway exposes:
- `GET /v1/health`
- `POST /v1/register`
- `GET /v1/device-status`
- `PUT /v1/backups`

The backup endpoint validates the archive checksum and SQLite quick_check, then stores the archive separately under received_backups. It does not merge it into the live database.

The inspected request dispatcher has no business transaction command, transaction push, transaction pull, acknowledgement, or cursor endpoint. Therefore, invoices, stock movements, payments, balances, and reports are not yet synchronized between Windows and Android through this gateway.

## Transaction synchronization foundations (not end-to-end)

- `transaction_sync_schema.dart` creates outbox, inbox, peer cursor, tombstone, conflict, entity identity, remote session, command receipt, and stock operation log tables.
- SQLite triggers append stock movement and FIFO allocation events to `sync_warehouse_operation_log`.
- `TransactionCommandExecutor` validates an approved device session and user permission, applies an injected callback in a SQLite transaction, and stores an idempotency receipt in that transaction.
- The executor is a reusable primitive; the inspected gateway does not dispatch requests to it, and no inspected business command handlers bind existing receipt/issue/sales/payment workflows to it.
- Outbox/inbox tables are not proof of a functioning delivery protocol: durable push/pull, acknowledgements, central sequence assignment, retries, and conflict resolution are not wired end-to-end.
- The identity table exists, but a complete entity identity/FK mapping and safe backfill strategy must be verified before cross-device document replay.

## Host identity and pairing observations

- The host refuses to start unless a TLS certificate and private key have already been stored through `configureTlsIdentity()`.
- The inspected code does not automatically provision this identity. The Windows deployment path must implement and test secure certificate/key provisioning before claiming a ready-to-use host.
- A pairing session currently accepts at most two device registrations before its pairing code is cleared. This is a per-session limit in the inspected implementation, not evidence of a tested three-phone deployment.
- The gateway binds to `anyIPv4`; Windows Firewall and LAN-only exposure need explicit deployment validation.

## Release blockers

1. Establish Windows as the sole authoritative host in the running app flow, including startup, TLS provisioning, LAN binding, enrollment, and host lifecycle.
2. Inventory existing business mutation methods and their complete side effects before defining command payloads.
3. Add a durable, authenticated command API that calls existing business logic through `TransactionCommandExecutor`; do not duplicate accounting or stock SQL in a parallel path.
4. Implement transaction identity mapping, outbox/inbox delivery, central ordering, acknowledgements, retries, and explicit conflict/rejection states.
5. Start with one end-to-end document workflow (receiving or issue), then extend to sales, returns, stock adjustments, and payments/cashbox.
6. Add integration tests for Android-to-Windows and Windows-to-Android visibility, duplicate delivery, interrupted retry, offline queueing, competing last-unit issues, permission enforcement, and matching reports.
7. Build and test a Windows installer only after the application runtime and data-preserving upgrade/backup/restore paths are validated.

## Non-regression constraints

- Keep Android production behavior and existing installed databases intact.
- Do not change schema version or migrations without an additive migration and upgrade tests.
- Do not share or merge live SQLite database files.
- Do not use last-write-wins for stock, documents, cashbox, or accounting.
- Do not claim cross-platform transaction sync is complete until the integration tests above pass.
