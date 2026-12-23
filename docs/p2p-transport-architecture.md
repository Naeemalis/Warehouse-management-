# P2P Connectivity Architecture for NaeemSoft-WMS

## Status and scope

Design baseline for the `feature/wms-p2p-connectivity-foundation` workstream. This document is an architecture decision record, not a claim that WAN P2P, WebRTC, signaling, TURN, or live transaction replication is implemented.

The existing local HTTPS gateway, QR enrollment UI, device registry, transaction outbox/inbox schema, operation journal, and Ed25519 identity primitive remain in place. This design adds a transport layer without changing warehouse business rules or replacing SQLite.

## Product topology

- Each customer company is an isolated tenant with a stable, random `tenant_id`.
- One warehouse authority is active for a tenant at a time.
- A tenant may enroll one primary phone and multiple secondary phones. The first release can be operated with two phones, but protocol limits must not hard-code a two-phone ceiling.
- Each phone owns its own SQLite database and device identity.
- Pairing is an enrollment/trust operation. It is not the same thing as an active network connection.
- Once two devices are enrolled, they may establish a connection locally or across the public internet without repeating enrollment, subject to network reachability.

## Connectivity decision

Use WebRTC DataChannels as the preferred peer transport:

1. The peers exchange session descriptions (SDP) and ICE candidates through a signaling service operated by NaeemSoft.
2. The signaling service authenticates the tenant and enrolled device identities, routes only the connection-establishment messages to the intended peer, applies rate limits, and expires pending sessions.
3. ICE uses STUN to discover candidate network paths and attempt a direct peer-to-peer connection.
4. If direct connectivity fails because of NAT, carrier-grade NAT, restrictive firewalls, or symmetric NAT, the peers may use a TURN relay.
5. The DataChannel carries the application protocol only after peer identity and tenant binding have been verified.

Direct P2P is best-effort, not guaranteed. TURN is a required fallback for reliable internet connectivity in difficult networks. TURN consumes bandwidth and creates an operating cost. The application must show whether a session is direct or relayed where the WebRTC implementation exposes that information.

The current HTTPS local gateway can remain available as a local-network fallback during staged rollout. It must not be presented as a global P2P solution: an RFC1918 LAN address and inbound listening port are not generally reachable across the internet.

## Signaling service boundaries

The signaling service is a rendezvous/control-plane component, not the warehouse database and not the transaction authority.

It may handle:
- tenant ID and enrolled device IDs;
- short-lived connection request IDs;
- authenticated SDP offers/answers and ICE candidates;
- short-lived presence/availability and expiry metadata;
- rate-limit and abuse-prevention metadata.

It must not handle:
- SQLite database files or backups;
- invoice, stock, customer, supplier, employee, or accounting payloads;
- reusable device secrets or private keys;
- authority-lease grants or business transaction acceptance.

Signaling messages must be authenticated, tenant-scoped, size-limited, rate-limited, and short-lived. The service must reject any attempt to route a message across tenant boundaries. Do not treat a tenant ID supplied by a client as proof of membership; derive authorization from the authenticated enrollment record.

## Tenant and device isolation

Every handshake and every application envelope must bind at minimum:
- protocol version;
- tenant ID;
- warehouse ID;
- sender device ID;
- intended peer device ID;
- session ID;
- message ID;
- authority fencing epoch when the message represents an operation;
- payload digest.

A device enrolled in tenant A must never discover, signal, pair with, or exchange application data with tenant B through the same signaling infrastructure. Tenant-specific encryption keys and device enrollment records must be cryptographically separated. No global shared tenant key.

## End-to-end application security

WebRTC DataChannels are protected by DTLS in transit. That is necessary but not sufficient for the product's trust model: the signaling service participates in connection setup, and relay infrastructure may carry encrypted transport packets.

Before enabling business data:
- authenticate peers using the enrolled Ed25519 device identities or a reviewed equivalent;
- bind the authenticated identities to the tenant, warehouse, and intended peer;
- use a fresh challenge/session nonce and reject replayed handshakes;
- add application-layer authenticated encryption for sensitive business envelopes, with keys derived or provisioned per tenant and per device relationship;
- rotate/revoke keys when a device is removed;
- never send private keys, TLS private keys, bearer tokens, or raw password material through signaling;
- keep TURN credentials short-lived and scoped.

Do not claim that signaling or TURN cannot read application content until application-layer end-to-end encryption is implemented and independently tested.

## Data synchronization boundary

The transport moves protocol envelopes; it does not decide business truth.

- Keep each device's SQLite database local.
- Do not copy or merge SQLite files as a live synchronization mechanism.
- Keep backup transfer as a separate recovery feature.
- Capture a complete business operation and its outbox envelope atomically.
- The primary authority validates and accepts, conflicts, or rejects the operation.
- Use globally unique transaction IDs, idempotency receipts, ordered sequences, acknowledgements, durable cursors, tombstones, and an auditable conflict queue.
- Do not use last-write-wins for invoices, stock movements, FIFO allocations, cashbox, or accounting records.
- A disconnected secondary may queue a locally prepared operation as pending, but it must not represent it as centrally accepted or mutate the primary's database.

## Single-writer and authority fencing

Transport connectivity does not grant write authority.

Every stock or financial mutation must be checked against the current authority identity and monotonically increasing fencing epoch. A stale device or partitioned former primary must be rejected even if its DataChannel remains open. The current schema's lease and claim tables are foundations only; they do not implement a safe distributed lease or quorum.

Until a reviewed lease/quorum protocol and physical partition tests exist:
- keep one designated primary as the only authority allowed to commit central warehouse mutations;
- secondary devices may queue pending operations and read acknowledged state;
- do not enable automatic failover or simultaneous independent stock writers;
- when authority cannot be proven, fail closed to read-only/pending mode.

A returning primary must reconcile the acknowledged operation log and pending queues before regaining write authority.

## Connection lifecycle

1. Enroll a device while physically near the primary using the existing verified QR/pairing workflow, extended with tenant and device-key binding.
2. The primary approves the device and assigns its operational role and capabilities.
3. Both peers register short-lived presence with the signaling service when online.
4. The initiating peer requests a session with a specific enrolled peer in the same tenant.
5. Signaling exchanges SDP and ICE candidates; STUN attempts direct connectivity and TURN is used when required.
6. Peers authenticate each other cryptographically and verify tenant, warehouse, protocol, and session binding.
7. Establish a bounded, versioned DataChannel application protocol.
8. Exchange cursors and acknowledgements, then send eligible outbox envelopes.
9. On disconnect, persist pending state locally and retry with backoff. Retries must be idempotent.

## Operational requirements

- Signaling availability must not be required for local warehouse operation or for an already-established DataChannel to continue where the transport permits.
- Connection failure must not corrupt or block local SQLite transactions.
- TURN credentials must be temporary; relay quotas and per-tenant usage must be monitored.
- Log connection state, direct-versus-relay path, protocol errors, and retry counts without logging business payloads or secrets.
- Provide a documented endpoint/configuration strategy for staging and production; do not ask each WMS customer to create a Supabase project or paste database credentials into the app.
- Keep server credentials and TURN shared secrets out of the mobile application. Use a credential service to issue short-lived TURN credentials.

## Implementation gates

1. Inventory the actual database migration/version and current Android build-generation pipeline on this branch.
2. Add transport interfaces and deterministic unit tests without changing existing device-sync behavior.
3. Select and pin a `flutter_webrtc` version only after checking the active Flutter/Dart SDK, Android Gradle/NDK toolchain, and supported Android versions.
4. Implement a small signaling service with tenant isolation, authentication, rate limits, expiry, and short-lived TURN credential issuance.
5. Add DataChannel connection tests for same-LAN, different networks, mobile carrier NAT, forced TURN relay, disconnect/reconnect, and app background/foreground transitions.
6. Wire device-key authentication and application-layer encryption; test wrong-tenant, wrong-peer, replay, revoked device, and altered-envelope rejection.
7. Integrate transport with outbox/inbox only after the transaction envelope and central acceptance path are verified.
8. Test two and three physical Android devices, including offline concurrency, duplicate delivery, network partition, power loss, and primary return.
9. Enable production features gradually behind a capability flag. Do not change existing invoice, inventory, accounting, or reporting workflows as part of the transport foundation.

## Explicit non-goals for the first transport milestone

- No cloud-hosted warehouse database.
- No Supabase database connection configured by each customer.
- No live replication of the entire SQLite database.
- No automatic failover or multi-writer stock model.
- No promise that direct P2P succeeds on every carrier/network.
- No claim that WebRTC transport alone provides application-level end-to-end confidentiality from signaling/relay infrastructure.
