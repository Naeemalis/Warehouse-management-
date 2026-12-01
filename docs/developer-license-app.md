# NaeemSoft Developer APK

## Purpose
A separate, offline Android application for the software owner to register organizations and issue 12-calendar-month Ed25519-signed activation tokens. It is not included in the organization WMS APK.

## Security model
- The developer APK generates a fresh Ed25519 key pair on first successful setup.
- The private seed is stored using Android encrypted secure storage (backed by Android Keystore); it is never displayed, copied, shared, or committed.
- The developer app displays only the public key. The matching public key must be installed in the organization WMS verifier before any token from this key can activate that WMS build.
- The previous public key/seed pair is not trusted for production because the private key was exposed.
- The developer PIN is a local access gate, not a recovery mechanism. Losing the device or clearing app data without a secure backup means the signing identity is lost. No private-key export is provided.

## Organization registration
The organization ID must be copied exactly from the organization's WMS setup screen. Never invent or reuse an ID. Organization records and serial history are stored locally on the developer phone.

## Offline limitation
This application signs tokens offline. An offline customer device cannot obtain an authoritative external clock; clock rollback resistance is therefore best-effort and not absolute.

## Release sequence
1. Build and install the separate developer APK.
2. Set the developer PIN and let it create the signing key.
3. Copy the displayed public key into the WMS verifier source, replacing the exposed key.
4. Build and test the organization WMS APK against a newly issued test token.
5. Only after verification, issue production tokens from the developer phone.
