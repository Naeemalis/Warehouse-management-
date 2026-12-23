# Signaling Server Protocol — NaeemSoft-WMS

## Status

Protocol specification for the P2P transport foundation on `feature/wms-p2p-connectivity-foundation`. This document defines the signaling control plane only. It does not claim that a production signaling server, STUN/TURN service, WAN connectivity, application-layer end-to-end encryption, or transaction replication is implemented.

The signaling service exchanges WebRTC negotiation metadata. It is not a warehouse database, transaction broker, authority-election service, or source of business truth.

## 1. Design goals and invariants

- Support independently sold customer installations using strict tenant isolation.
- Support one primary device and multiple enrolled secondary devices; do not hard-code a two-device limit.
- Allow an already-enrolled peer to reconnect from a different network without repeating physical QR enrollment.
- Prefer direct WebRTC connectivity where possible; allow TURN relay when direct connectivity fails.
- Keep warehouse payloads and SQLite data off the signaling service.
- Treat every client-supplied identity field as untrusted until bound to an authenticated server-side device record.
- Make reconnects, duplicate delivery, expiry, and server restarts safe and explicit.
- Signaling success must never grant warehouse write authority.

## 2. Terminology

| Term | Meaning |
|---|---|
| Tenant | One independently operating customer/company installation |
| Warehouse | The tenant's warehouse scope |
| Device | An enrolled physical application installation with a cryptographic identity |
| Session | A short-lived negotiation between exactly two enrolled devices |
| Initiator | Authenticated device that requests a session and creates the SDP offer |
| Recipient | The specific enrolled peer expected to answer |
| Signaling server | Authenticated WSS rendezvous service that routes SDP/ICE metadata |
| STUN | Service used by ICE to discover candidate network paths |
| TURN | Relay service used when a direct peer path cannot be established |

## 3. Transport and endpoint

Production signaling uses WebSocket Secure (WSS) only. Plain `ws://` is prohibited outside isolated local development.

The mobile client receives a deployment endpoint from trusted application configuration, for example:

```text
wss://signaling.example.com/v1/connect
```

The example hostname is illustrative and is not a deployed endpoint.

Requirements:
- TLS certificate validation must use the platform trust store or an explicitly reviewed certificate-pinning/rotation design. Never accept all certificates.
- Authenticate during the WebSocket upgrade using a short-lived access token issued by the NaeemSoft device-authentication service. Do not place tokens in query strings.
- Tokens must be scoped to one tenant, one warehouse, one device, and the signaling audience; they must expire quickly and be revocable.
- The server derives tenant, warehouse, and device identity from the verified token/session. It must not trust those values merely because they appear in a JSON message.
- Do not embed a permanent signaling secret, TURN shared secret, or service credential in the APK.
- Apply connection, message, and per-device rate limits before allocating expensive peer/session state.

## 4. Wire envelope

All messages are UTF-8 JSON objects. The first protocol version is `1`. Unknown fields and unsupported versions are rejected rather than silently ignored.

Client-to-server envelope:

```json
{
  "v": 1,
  "type": "session.create",
  "request_id": "uuid",
  "tenant_id": "tenant-uuid",
  "warehouse_id": "warehouse-uuid",
  "session_id": "session-uuid",
  "peer_device_id": "device-uuid",
  "body": {}
}
```

Server-to-client envelope:

```json
{
  "v": 1,
  "type": "session.created",
  "request_id": "uuid",
  "session_id": "session-uuid",
  "server_time": "2026-12-23T00:00:00Z",
  "expires_at": "2026-12-23T00:02:00Z",
  "body": {}
}
```

Envelope rules:
- `request_id` is a client-generated unique UUID used to correlate one request and its response.
- `session_id` is a cryptographically random UUID generated for one negotiation attempt. A retry after terminal failure creates a new session ID.
- The server binds the authenticated sender device ID from the token; any sender field in a client body is forbidden.
- Tenant and warehouse fields are checked against token claims and the enrolled device record. Mismatch closes/rejects the request and is security-audited.
- The recipient is selected by exact enrolled device ID. Broadcast-to-tenant routing is not supported.
- Timestamps are server-authored in responses. Client clocks do not determine authorization or session expiry.
- The server must reject duplicate request IDs within the token's replay window.

## 5. Message types

### Client to server

| Type | Required body | Purpose |
|---|---|---|
| `presence.heartbeat` | `client_state` | Refresh short-lived online presence |
| `session.create` | `peer_device_id`, `role` = `offerer` | Request a new session with one enrolled peer |
| `sdp.offer` | `description` | Deliver an SDP offer to the session recipient |
| `sdp.answer` | `description` | Deliver an SDP answer to the session initiator |
| `ice.candidate` | `candidate`, optional `sdp_mid`, `sdp_mline_index` | Deliver one ICE candidate |
| `session.close` | `reason_code` | Close a session and notify its peer |
| `session.resume` | `last_seen_server_event_id` | Resume delivery for a still-valid session after reconnect |

### Server to client

| Type | Required body | Purpose |
|---|---|---|
| `presence.updated` | `device_id`, `availability` | Report peer availability within the same tenant/warehouse |
| `session.created` | `recipient_device_id`, `expires_at` | Confirm session creation |
| `session.requested` | `initiator_device_id`, `role` = `answerer` | Notify recipient of an incoming offer session |
| `sdp.offer` | `description` | Forward offer to the exact recipient |
| `sdp.answer` | `description` | Forward answer to the exact initiator |
| `ice.candidate` | candidate fields | Forward candidate to the exact peer |
| `session.closed` | `reason_code` | Notify peer that the session ended |
| `request.accepted` | `request_id` | Confirm server accepted a signaling message for routing |
| `error` | `code`, `retryable` | Return a stable machine-readable failure |

The server's `request.accepted` means only that the signaling service accepted the metadata for routing. It does not mean the peer received it, the DataChannel opened, or any warehouse operation was accepted.

## 6. Session state machine

Permitted server-side session progression:

```text
created -> offer_routed -> answer_routed -> negotiating -> closed
    |            |              |              |
    +------------+--------------+--------------+-> expired
    +------------+--------------+--------------+-> rejected
```

Rules:
- A session has exactly one initiator and one recipient.
- Only the initiator may send the first offer.
- Only the recipient may answer that offer.
- ICE candidates may be sent only by the authenticated session participant and only to the other participant.
- SDP and ICE messages are rejected after session closure or expiry.
- A session cannot be rebound to a different peer or tenant.
- A renegotiation policy must be explicitly versioned; version 1 permits one offer/answer exchange per session. Create a new session for a fresh negotiation.
- The server does not mark the WebRTC connection as connected. Only the peers observe ICE/DataChannel state.

## 7. Authorization and tenant isolation

For every request, the server must:
1. Validate the access token signature, issuer, audience, expiry, revocation status, and required scopes.
2. Load the enrolled device record using the authenticated subject.
3. Derive tenant ID, warehouse ID, and device ID from trusted claims and the device record.
4. Verify the requested peer is active, enrolled, and belongs to the same tenant and warehouse.
5. Verify the session's initiator/recipient roles and state transition.
6. Enforce message-size, rate, expiry, and replay limits.
7. Route only to the exact authorized peer connection.

Mandatory negative tests:
- Tenant A device attempts to signal Tenant B device.
- Device uses another device's claimed ID.
- Peer belongs to the same tenant but a different warehouse.
- Revoked, disabled, unknown, or expired device token.
- Sender tries to answer its own offer or send ICE for an unrelated session.
- Recipient ID is changed after session creation.
- Reused request ID or replayed signaling message.
- A third device attempts to inject SDP/ICE into a two-party session.

All such attempts must fail closed. Security logs must identify the authenticated device and reason code without recording access tokens, private keys, SDP bodies, ICE credentials, or application payloads.

## 8. SDP and ICE validation limits

Initial protocol limits (server configuration; keep aligned with the Flutter client codec):

| Item | Maximum |
|---|---:|
| Complete WebSocket JSON message | 270 KiB |
| SDP description | 256 KiB |
| ICE candidate string | 16 KiB |
| Identifier string | 256 UTF-8 characters |
| Concurrent negotiating sessions per device | 4 |
| Pending ICE messages per session and direction | 256 |
| Session negotiation lifetime | 120 seconds |
| Presence heartbeat interval | 25 seconds |
| Presence expiry without heartbeat | 75 seconds |

Implementation may choose stricter limits after measuring real SDP sizes. It must not silently truncate messages. Reject malformed JSON, non-object JSON, wrong field types, unknown message types, invalid UUIDs, invalid SDP type, negative ICE line indices, oversized strings, and excess pending candidates.

Do not persist SDP/ICE as durable history. Store only the minimum ephemeral routing state needed for delivery and cleanup.

## 9. Delivery, reconnect, and expiry

- Signaling delivery is best-effort and short-lived; it is not a durable message queue.
- If a recipient is offline, the server may retain a bounded offer/answer/ICE buffer only until the session expiry. It must not queue indefinitely.
- Each routed event receives a server-generated event ID and monotonic per-session sequence.
- A reconnecting participant may resume an unexpired session using its authenticated identity and last seen event ID.
- Replayed events are harmless because the client signaling guard validates session direction and message IDs.
- If the session expired, either participant disconnected beyond the grace period, or the server lost required state, return a terminal error and require a new session.
- Clients reconnect with exponential backoff and jitter; do not create parallel sessions on every retry.
- Heartbeats indicate signaling presence only. They do not prove DataChannel reachability or authority availability.
- An established DataChannel may continue if signaling disconnects, but recovery/renegotiation requires signaling again.

Suggested stable error codes:

| Code | Meaning | Retryable |
|---|---|---|
| `AUTH_REQUIRED` | Missing or invalid authentication | No |
| `DEVICE_REVOKED` | Device is revoked/disabled | No |
| `TENANT_SCOPE_MISMATCH` | Tenant/warehouse scope mismatch | No |
| `PEER_UNAVAILABLE` | Peer is not currently reachable through signaling | Yes |
| `SESSION_NOT_FOUND` | Unknown or expired session | No; create a new session |
| `SESSION_STATE_INVALID` | Message violates session state/role | No |
| `MESSAGE_TOO_LARGE` | Message exceeds configured limit | No |
| `RATE_LIMITED` | Rate limit exceeded | Yes, after backoff |
| `PROTOCOL_UNSUPPORTED` | Unsupported protocol version/type | No |
| `SERVER_BUSY` | Temporary server capacity issue | Yes |

## 10. STUN and TURN provisioning

The signaling/authentication backend issues short-lived ICE server configuration after authenticating the device. The mobile app must not contain a permanent TURN shared secret.

Example response body:

```json
{
  "ice_servers": [
    { "urls": ["stun:stun.example.net:3478"] },
    {
      "urls": [
        "turn:turn.example.net:3478?transport=udp",
        "turns:turn.example.net:5349?transport=tcp"
      ],
      "username": "short-lived-username",
      "credential": "short-lived-credential"
    }
  ],
  "expires_at": "2026-12-23T00:10:00Z"
}
```

- The example hostnames and credentials are placeholders, not working service settings.
- TURN credentials must be tenant/device scoped where practical, short-lived, rate-limited, and revocable.
- Monitor relay bandwidth and per-tenant usage; define quotas and cost alerts before commercial rollout.
- Support UDP and a TCP/TLS fallback for restrictive networks where the TURN provider supports it.
- Test forced-relay mode. A successful STUN lookup alone is not proof that a peer path works.
- Expose the selected path (direct or relay) in diagnostics when the WebRTC library provides reliable candidate-pair information.

## 11. Security boundary and application data

The signaling server handles SDP/ICE metadata only. It must never accept inventory, invoices, payments, SQLite files, backups, or transaction envelopes.

WebRTC DataChannels use DTLS, but this protocol does not by itself establish the application's promised end-to-end identity and confidentiality model. Before transmitting business data:
- authenticate both peer device keys against approved enrollment records;
- bind the key proof to tenant, warehouse, peer IDs, session ID, and a fresh challenge;
- reject replayed or downgraded handshakes;
- implement reviewed application-layer authenticated encryption if confidentiality from signaling/relay infrastructure is a product requirement;
- revoke and rotate relationship keys when a device is revoked;
- verify integrity and idempotency of every application envelope.

Do not claim that TURN or signaling operators cannot read application data until application-layer encryption and its key lifecycle are implemented and tested.

## 12. Relationship to WMS authority and transaction sync

A signaling session never grants write authority.

The existing transaction replication design remains authoritative:
- each device has its own SQLite database;
- business operations are captured atomically with outbox records;
- the primary validates and accepts/rejects operations;
- unique operation IDs, durable acknowledgements, central sequence, and conflict records are required;
- stock, invoices, cashbox, and accounting must not use last-write-wins;
- a secondary may retain pending work while disconnected but must not label it centrally accepted;
- one primary writer remains in force until a separately reviewed lease/quorum and fencing protocol is implemented.

A DataChannel packet is merely a transport delivery. The receiver's application protocol must authenticate, deduplicate, validate, and explicitly acknowledge each operation.

## 13. Observability and data retention

Record:
- connection/session IDs;
- authenticated device IDs and tenant scope;
- state transitions and stable error codes;
- message sizes and rate-limit events;
- negotiation duration and expiry;
- direct-versus-relay outcome when known;
- aggregate TURN bytes per tenant.

Do not record:
- bearer/access tokens;
- private keys or TURN shared secrets;
- raw SDP/ICE in routine logs;
- warehouse or accounting payloads;
- passwords or password verifiers.

Ephemeral session metadata and queued negotiation messages are deleted at session close/expiry. Define and enforce a short maximum retention window for security audit metadata, excluding secrets and message bodies.

## 14. Server implementation and deployment gates

1. Confirm the active Flutter/Dart versions and exact locked `flutter_webrtc` API before finalizing client/server assumptions.
2. Select a maintained WSS server stack and deployment region strategy; publish a versioned OpenAPI/JSON schema or equivalent contract for token issuance and ICE configuration.
3. Implement authentication middleware that derives identity from verified tokens and loads active device enrollment.
4. Implement tenant-scoped presence, session state machine, exact-peer routing, expiry, bounded buffering, heartbeat, and reconnect/resume.
5. Add schema validation, rate limiting, connection quotas, observability, and secret-safe logs.
6. Deploy STUN/TURN with short-lived credentials, bandwidth monitoring, quotas, and cost alerts.
7. Add automated isolation, replay, malformed-message, oversized-message, expiry, reconnect, and abuse tests.
8. Test two and three physical Android devices on same Wi-Fi, separate Wi-Fi networks, mobile carrier networks, forced TURN relay, app background/foreground, network switching, and server restart.
9. Only after device-key authentication and application-envelope security tests pass, connect the DataChannel to the existing transaction outbox/inbox.
10. Keep the feature disabled by default until all release gates pass. Existing WMS workflows must remain unchanged.

## 15. Explicit non-goals

- No cloud-hosted SQLite or central warehouse database.
- No customer-supplied Supabase project or database key.
- No full SQLite file transfer as live synchronization.
- No signaling-based warehouse authorization or primary election.
- No automatic failover or multi-writer stock mutation.
- No guarantee that direct P2P works on every ISP or mobile carrier.
- No claim of production WAN connectivity until real-device STUN/TURN tests pass.
