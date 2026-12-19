# Authentication and local sessions

## Implemented

- The application now starts behind `AuthGate`; the warehouse home is not constructed until a user authenticates or a valid local session is restored.
- First launch with an empty users table offers a first-administrator account setup. It requires a full name, unique username, and password of at least eight characters.
- New passwords use versioned PBKDF2-HMAC-SHA-256 credentials with 600,000 iterations, a cryptographically random 16-byte per-user salt, and a 256-bit derived key. The algorithm/work factor are encoded in the stored hash so future migrations can be versioned.
- A single local session is stored in SQLite table `user_sessions` (schema version 12). It survives app restarts and remains valid until explicit sign-out, account deactivation, or password-hash change.
- Session restoration joins the session to the current user record and requires `users.is_active=1` and an exact match between the stored password-hash snapshot and the current hash.
- Deactivating a user deletes that user's local session immediately. Updating a user's password also deletes that user's local session immediately; the password-hash snapshot check is an additional restore-time safeguard.
- Login, first-account setup, language selection, and sign-out are available in Arabic, English, and French.

## Data flow

1. On app startup, `AuthGate` calls `restoreUserSession()`.
2. If no valid session exists and there are no users, the first-administrator setup is shown.
3. Otherwise, the login screen calls `authenticateUser()`.
4. Successful authentication replaces the single local session row.
5. Sign-out deletes that row and returns to the login screen.

## Security boundary and remaining work

- This is a local-device authentication layer for the current offline-first SQLite application. It is not a central identity provider and does not synchronize sessions between devices.
- Existing legacy SHA-256 accounts remain able to sign in. After a successful legacy-password verification, the app transparently derives a PBKDF2 credential and replaces the old hash before creating the new session. Invalid or unsupported PBKDF2 work factors fail closed.
- Market intelligence repository methods continue to require explicit permission keys. The first administrator is not silently granted confidential competitor access.
- The next integration step is to pass the authenticated user ID into permission-aware navigation and market analytics screens, then add automated SQLite migration/session tests and verify the Android CI build.

## Primary administrator and user-account authority

- The first account created on an empty warehouse database is marked as the immutable primary administrator (`users.is_primary_admin=1`).
- A partial unique index prevents more than one primary administrator from being designated in a single local database.
- The primary administrator alone may create users, update user records, reset passwords, deactivate accounts, or delete accounts.
- These restrictions are enforced in the database access layer, not only by hiding interface controls. Account-management methods require the authenticated primary-administrator user ID and reject other users.
- The primary administrator cannot be deactivated or deleted through the account-management methods.
- Resetting a password revokes all local sessions for that account. Deactivating or deleting an account also prevents further sign-in.
- Users cannot change their own passwords through the user-management interface.
- Database schema version 36 adds the primary-administrator marker and migrates existing databases by designating the earliest existing user as primary administrator.

## Multi-device security boundary

The primary-administrator marker is stored in each local SQLite database. Account creation and management now fail closed on a paired secondary phone (detected by its locally stored host URL and device token); the first-admin setup is also blocked on such a paired client. The primary phone remains the only supported place to administer accounts. This is a local guard, not cross-device account replication: user records, password changes, and revocations are not yet synchronized to other SQLite databases. An unpaired clone or manually copied database is not cryptographically distinguishable from the primary phone by this guard. Do not treat this as a completed multi-device identity boundary. Secure transport, device-bound cryptographic identity, account-change replication, acknowledgements, and authority fencing remain required before multi-device credential synchronization.


## Password credential hardening

- First-administrator creation, primary-admin user creation, and primary-admin password reset all use the same PasswordSecurity implementation.
- New credentials use PBKDF2-HMAC-SHA-256 (600,000 iterations), a fresh 16-byte cryptographically random salt, and a 256-bit derived key.
- The stored hash is versioned (pbkdf2-sha256) and stores its work factor; the per-user salt remains in the existing users.password_salt column. No schema migration is required.
- Legacy SHA-256 credentials are verified only for compatibility, then upgraded immediately after successful authentication. Users are not forced to reset passwords solely because of this migration.
- Tests cover PBKDF2 verification, salt uniqueness, incorrect passwords, malformed work factors, and legacy compatibility.
- This hardens local password storage. It does not yet implement signed device identity, cross-device account-change replication, request replay protection, or authority fencing.
