# Remote Product Management Acceptance Tests

These tests apply to the host-authoritative product management flow on
`feature/live-catalog-and-movement-sync`.

## Preconditions

- Host device has completed first-run setup and is hosting the warehouse database.
- A second device is paired and approved by the host.
- The second device signs in with an active employee account on the host.
- The host and client use the same current application build.
- No client-side warehouse database is created for the paired device.

## Authorization

1. A paired device without an employee session cannot read the catalog or mutate products.
2. An expired, revoked, or password-invalidated employee session is rejected.
3. A device whose pairing has been revoked cannot read or mutate products.
4. A user with the `products.manage` role permission can create, edit, and deactivate products.
5. An explicit user-level denial overrides an allowed role permission.
6. A user with no effective permission cannot mutate products.
7. A Primary Admin can manage products.
8. Every successful mutation creates an `audit_log` entry containing actor, device, action, stable product identity, and before/after digest where applicable.

## Product creation

1. Create a product with a unique code, name, category, base unit, tracking mode,
   purchase and issue prices, minimum stock, multiple units, and aliases.
2. Verify the new product is stored only in the host database.
3. Refresh the client catalog and verify the product and its related units/aliases appear.
4. Attempt a duplicate product code and verify the transaction is rejected without
   leaving partial product, unit, alias, audit, or idempotency rows.
5. Reject negative prices, negative minimum stock, non-finite or non-positive unit
   factors, duplicate unit names, missing base unit, base-unit factor other than 1,
   and anything other than exactly one purchase unit.

## Product editing

1. Edit only the product name and prices while keeping the same unit names.
2. Verify the update succeeds without a UNIQUE constraint failure.
3. Verify each retained unit keeps its original `sync_uid`.
4. Add a new unit and verify it receives a new stable `sync_uid`.
5. Remove a unit and verify its existing row is deactivated rather than physically deleted.
6. Change aliases and verify the refreshed catalog contains the new alias set.
7. Change the selected purchase unit to another existing unit and verify the update succeeds
   regardless of the incoming unit order, with exactly one active purchase unit.
8. Verify the product's stable `sync_uid` remains unchanged.

## Deactivation and history

1. Deactivate a product from the client.
2. Verify the host marks it inactive; it is not physically deleted.
3. Verify the product no longer appears in the active catalog after refresh.
4. Verify existing historical documents and product references remain intact.

## Idempotency and transport

1. Submit a create or update request and simulate a connection loss after the host commits.
2. Retry using the same idempotency key.
3. Verify the host returns the original response and does not duplicate the product,
   units, aliases, audit entry, or catalog changes.
4. Verify the client reuses the same idempotency key for its one automatic transport retry.
5. Reuse an idempotency key with a different payload, action, product identity, or employee
   on the same device; verify the host returns HTTP 409 and performs no second mutation.
6. Verify a retry with the original actor and identical request returns the original response.
7. Verify the idempotency fingerprint column is present after upgrading an existing
   version-50 host database to version 51.

## Client isolation and scope

1. Inspect the paired device storage and verify no product/business rows are written
   to a local warehouse database.
2. Disconnect the host and attempt to create, edit, or deactivate a product.
3. Verify the operation fails closed; no local queue or local product copy is created.
4. Verify stock movements, receiving, issuing, invoices, returns, and cashbox remain
   unavailable on the client in this stage.

## Completion criteria

Do not mark this stage complete until:

- Android and Windows CI pass on the same latest commit.
- Automated tests cover validation, authorization precedence, idempotency, and
  stable unit identity during edits.
- The acceptance scenarios above pass on two physical devices.
- The host database is confirmed as the only business-data writer.
