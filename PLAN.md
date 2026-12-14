# dart-sfu: production plan

dart-sfu is a fork of `dart-webrtc/example/ion_style_sfu` (at dart-webrtc
`fd40a5d`), hardened into a production SFU that scales out across many
nodes.

It depends by path on `../dart-webrtc` (WebRTC, DTLS, SRTP, ICE) and
`../dart-turn-server` (embedded TURN). It replaces dart-galene, whose design
is single-server.

## Ground rules

- **Testing is king.** Write tests first where a spec exists. Turn every bug
  into a regression test. Mutation-check each phase before committing.
- **One commit per phase**, with the gate green: `dart analyze` clean and
  `dart test -j 1` passing.
- **dart-webrtc changes** are additive work packages (W17, W18, …) with
  their own tests and changelog entries, committed in dart-webrtc. The
  dart-pbx agent also uses dart-webrtc, so nothing is renamed or broken.
- **Tests bind only ephemeral ports.** Windows reserves UDP ranges (Hyper-V
  and WSL), so a fixed port is a flaky test on someone's machine.

## Decisions

| Topic | Choice |
|---|---|
| Cluster membership and room ownership | **Redis**: node registry with heartbeat TTLs, room ownership leases, pub/sub for cluster events. It replaces the static `--peers` list and the fixed hash ring. |
| Client auth | **JWT access tokens**, HS256 and RS256 (with JWKS), carrying per-room grants (`publish`, `subscribe`, `admin`), as LiveKit does. |
| TURN | **Embedded** dart-turn-server in each node. TURN REST credentials are issued in the `joined` message. |
| Deployment | **systemd** unit and Linux runbook. |
| Media ports | **One UDP mux port per session shard** (`RtcUdpMux`), taken from a configured range. Unbindable ports (reserved or busy) are skipped. This replaces fixed 64-port slices. |

## Baseline (phase 0) ✅

- The fork, renamed to `dart_sfu`.
- 562 tests pass. 17 fail only because their hard-coded RTP slices fall in
  Windows' excluded UDP ranges (49285–49584, 51365–51782, 56496–56695 here).
- **NEXT-SESSION.md status:**
  - #2 (renegotiation DTLS alert) and #3 (duplicate uid) are already fixed
    in the code.
  - #1 (a late joiner never publishes) was never reproduced off loopback.
    It gets a two-client test in phase 2.
  - #4 (an encrypted DTLS alert mis-decoded) is cosmetic, in dart-webrtc.

## Phases

1. **Media ports.** ✅
   - Each shard serves all its peer connections through one `RtcUdpMux`
     socket (`Sfu.mux()`, `bindMediaMux`), taken from `--rtp-ports`
     (default 50000-60000) from a random start; ports that are taken or
     reserved by the OS are skipped. Binds are exclusive. A failed bind is
     retried on next use. Ports are freed with the shard, which also fixes
     the old slot allocator running past 65535 after ~1000 sessions.
     `--rtp-base N` still works and means `N-65535`.
   - Every test binds ephemeral ports: 584 pass, none fail.
   - dart-webrtc did lose refused sends: W17 (`41d5ee4`) queues and retries
     them in `RtcUdpTransport`/`RtcUdpMux` (a 500-datagram burst lost
     ~25%) and drains every pending datagram per read event.
   - Mutation: 12 mutants, 2 equivalent survivors (dropping the
     `max < min`/`min < 1` checks - `Random.nextInt`/`bind` still throw
     `ArgumentError`; the checks only give a clearer message).
2. **Correctness bugs and hot-path hygiene.**
   - A two-client end-to-end test with dart-webrtc peers on 127.0.0.1 and
     127.0.0.2, both publishing and both receiving (NEXT-SESSION #1).
   - Hot-path `print`s become levelled, structured logging, quiet by
     default.
   - The encrypted DTLS alert decode (#4) is fixed in dart-webrtc.
3. **Configuration and operations.**
   - A YAML config file, with environment and command-line overrides, all
     validated at startup.
   - Structured JSON logs.
   - SIGTERM and SIGINT trigger a graceful drain with a deadline.
   - WSS (TLS) on signalling.
   - `/healthz` (liveness) and `/readyz` (readiness: draining, Redis, load)
     become separate endpoints.
   - Limits on message size and rate per connection.
4. **Authentication and authorisation.**
   - JWT verification: HS256, plus RS256 with JWKS fetched and cached by
     `kid`. Checks `exp`/`nbf`/`iss`/`aud` with clock-skew leeway.
   - Grants per room (`room`, `canPublish`, `canSubscribe`, `roomAdmin`,
     `name`, `metadata`).
   - Grants are enforced on join, offer and admin actions.
   - Per-IP join rate limiting.
   - The admin and room-service API takes admin tokens.
   - The static bearer token remains only as a development option.
5. **Redis cluster.**
   - A RESP client of our own: pipelining, pub/sub, reconnect with backoff,
     and Lua `EVAL` for atomic leases.
   - **Node registry:** `node:<id>`, with load, addresses and a heartbeat
     TTL.
   - **Room ownership:** a lease (`SET room:<sid> NX PX`), renewed by the
     owner. Placement picks the least-loaded live node.
   - **Failover:** when the owner's lease lapses, a surviving node takes
     the room, and clients get a `reconnect` hint with the new node's
     address.
   - Cascade relays discover their peers through the registry.
   - **Pub/sub** carries cluster events (kick, mute, room close) to the node
     that owns the room.
   - **Tests:** unit tests against an in-process fake RESP server, plus
     integration tests against a real Redis (WSL), opt-in through
     `REDIS_URL`.
6. **Embedded TURN.**
   - dart-turn-server runs in each node (UDP and TCP, optional TLS) with a
     shared REST secret.
   - The `joined` message carries `iceServers` with short-lived
     credentials.
   - Relay port range, quotas and peer policy are configured.
7. **Deployment.**
   - A systemd unit (hardening options, `LimitNOFILE`, restart policy, the
     drain as `ExecStop`).
   - A Linux runbook: UDP buffer sysctls, firewall ports, TLS certificates,
     Redis, a multi-node layout and upgrades without downtime.
   - An AOT-compiled binary (`dart compile exe`).
8. **Proof at scale.**
   - A multi-node soak test with real peer connections, killing the room
     owner to check failover.
   - A browser end-to-end test with headless Chrome and fake media.
   - Published capacity numbers per node.
