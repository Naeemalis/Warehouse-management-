# Remote product management contract

Date: 2026-12-29
Target branch: `feature/live-catalog-and-movement-sync`

## Scope

This milestone adds product-catalog management from a paired client while
keeping the host SQLite database as the only business database. It does not
authorize stock movements, invoices, cashbox entries, or finance operations.

## Authority and security

1. The host is the only writer for `products`, `product_units`, and
   `product_aliases`. A client must never insert or update these tables locally.
2. Every request must use HTTPS with the already-pinned host certificate, an
   approved device bearer token, and a valid host-issued employee session.
3. The host must resolve the employee from the session on every request. It
   must reject revoked/unapproved devices, expired sessions, disabled users,
   and password-hash snapshot mismatches.
4. Product writes require the explicit `products.manage` permission, or the
   primary-administrator authority. A role name such as "Admin" is not by
   itself an authorization check. Explicit user-level denial overrides a role
   grant. The permission must be seeded in the host database and manageable
   through the existing permissions interface.
5. The host records an audit event for each create, update, and deactivate:
   actor user ID, device ID, action, stable product sync UID, timestamp, and
   before/after digest. Never record passwords, session tokens, or private keys.
6. A write request carries a caller-generated idempotency key. The host stores
   the key and its result atomically with the product mutation so a retry
   cannot create a duplicate product or duplicate catalog event.
7. Validate all input on the host: required name and base unit, allowed
   tracking mode, nonnegative prices and minimum stock, positive unit
   conversion factors, unique product code, unique unit names per product,
   and at most one active purchase unit per product.
8. Use stable `sync_uid` values in all remote requests. Never expose SQLite
   integer IDs as cross-device identities.
9. Product deletion is not physical deletion. Deactivate the product and its
   active units; preserve references from historical documents and stock
   movements. The existing catalog snapshot excludes inactive/unapproved rows.
10. All changes occur in one SQLite transaction. Database triggers in
    `product_catalog_sync_schema.dart` append catalog change events; do not
    bypass or manually duplicate those triggers.

## Proposed host API

All endpoints are versioned under `/v1`.

- `POST /v1/products`: create a product and its units/aliases atomically.
- `PUT /v1/products/{product_sync_uid}`: update product fields and reconcile
  units/aliases by stable unit UID; reject unknown or foreign product UIDs.
- `POST /v1/products/{product_sync_uid}/deactivate`: deactivate product and
  all active units without physical deletion.
- `GET /v1/catalog/snapshot`: retain the existing authorized read-only
  snapshot endpoint.

Write response includes the stable product UID, normalized saved values, and
host-generated timestamp. A client refreshes the snapshot after a successful
write; it does not optimistically mutate a local warehouse database.

## Required client behavior

- Provide a dedicated remote product-management screen after host employee
  sign-in, gated by the host-provided effective permission.
- Create/edit forms use the same business fields as the host product form,
  including base unit, tracking mode, purchase/issue prices, minimum stock,
  units, conversion factors, sale prices, purchase-unit designation, and aliases.
- On network loss or host rejection, preserve the unsent form in transient
  memory only, show a clear error, and do not save a local business record.
- After success, fetch the authoritative host snapshot and show the saved
  host values.
- No stock quantity or opening balance is edited through product maintenance.

## Required automated tests

- Missing device token, unknown device, revoked device, missing employee
  session, expired/revoked session, disabled user, changed password, and
  missing `products.manage` permission all reject writes.
- Primary administrator and explicitly authorized employee can create/update/
  deactivate products.
- Explicit user-level denial overrides a role-level grant.
- Duplicate idempotency key returns the original result without a second
  product or second catalog event.
- Invalid prices, factors, duplicate code/unit, invalid tracking mode, and
  multiple purchase units are rejected without partial writes.
- Update and deactivate preserve historical document/stock foreign keys.
- Catalog snapshot on another paired device reflects committed changes.
- Client creates no local warehouse database and performs no local product
  writes, including when the host is unreachable.
- Concurrent update attempts are serialized by the host transaction and
  return a conflict when the supplied product revision is stale.

## Release gate

Do not expose the client management UI until host authorization, idempotency,
audit logging, transactional validation, and the negative tests are implemented.
Do not enable stock, invoice, cashbox, or financial mutations as part of this
catalog-management milestone.
