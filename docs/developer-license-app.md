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

## Annual renewal flow
- The developer-app PIN is the developer's private master access password (similar to a backup password). It is set and retained by the developer; the organization owner never receives it.
- The organization APK does not contain the developer PIN or private signing key. Renewal is performed by issuing a fresh Ed25519-signed license token from the developer APK and entering that token in the organization APK.
- The signed token grants 12 calendar months. The organization APK checks expiry automatically while running and again on launch. Once expired, it blocks normal use and displays the automatic status marker `000000000`; this marker is not a password and cannot unlock the application.
- The developer visits the organization, unlocks the developer APK with the private master PIN, selects the organization, issues its next license, and enters/shares the resulting token. The new 12-month period begins according to the signed token's start date.
- Offline expiry checks use the device clock with best-effort rollback detection; an ordinary Android device cannot provide a fully authoritative clock while permanently offline.
