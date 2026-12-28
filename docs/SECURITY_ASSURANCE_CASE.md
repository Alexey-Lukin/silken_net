# SilkenNet — Security Assurance Case

> **Purpose.** A documented, structured argument that SilkenNet's security requirements are adequately
> justified for its environment. It states the top-level security **claims**, the **threat model**, the
> **trust boundaries** and the guard that enforces each, the **secure-design principles** applied, how
> **common implementation weaknesses** are countered, and — honestly — the **residual risks** that are not
> yet fully closed.
>
> **Scope.** The software produced by the project: the Rails backend (`app/`, `lib/`, `config/`), the STM32
> firmware (`firmware/`), the Solidity contracts (`contracts/`), and the CI/CD + deploy configuration
> (`.github/`, `deploy/`, `terraform/`). It excludes third-party infrastructure operated by others
> (Postgres, Redis, the chains, the operator of whatever host runs the backend) except where SilkenNet code defends against
> their misbehaviour.
>
> **Status.** Living document, written and maintained together with an AI agent; no separate human review and no
> independent review is recorded. Last full pass 2026-07-16. This is a *synthesis*: it argues and points to the
> canonical homes for mechanism detail rather than restating them (one-home, registered in
> [`00_06`](00_06_SSOT_Documentation_Standard.md)). Open items are tracked in
> [`00_07`](00_07_Action_Plan_Tracker.md) (`SEC.*` / `FW.*` IDs).

---

## 1. Security claims

The argument below justifies these top-level claims:

1. **Without the device's own key, telemetry cannot be forged or replayed into the anchored record without
   detection** — a claim about the CCM frame, the only telemetry the firmware source sends since 2026-12-28
   and not yet run on silicon. Until step (5) of the ECB cut the server still parses, by default, the retired ECB
   record, which carries no integrity tag. A holder of the
   device key is bounded only by the 5-bit cap (the DCI bullet below says so). A device cannot
   inflate `growth_points` — carried in the leaf the weekly anchor seals; since the W1 cut (2026-12-04) no
   token is minted from them — by spoofing firmware, replaying old packets, or tampering on the radio link,
   without tripping at least one independent guard.
2. ~~**Funds cannot be double-minted or double-spent.**~~ Removed with its subject by the W1 cut (2026-12-04,
   founder verdict «П4 — W1», [`01_03 §4`](01_03_Node_Rulings.md)): the backend issues no tokens and holds no
   funds; the only on-chain write left is the weekly anchor, with its double-anchoring guard
   ([`05_04`](05_04_Ethereum_L1_State_Anchor.md)).
3. **Signing keys are appropriately separated.** Release-signing keys are ephemeral and never on the
   distribution registry; since the W1 cut the backend holds no token-signing key (the minter key left the secret set; the slasher key — with W2, 2026-12-03), and the only on-chain signer is the weekly anchor's key, whose contract admin is a keyless address; the device-key
   roadmap targets non-extractable hardware keys.
4. **The web tier resists the common web-application weakness classes** (OWASP Top 10, 2021).
5. **The published container image is cryptographically verifiable** (signed build provenance, [`SECURITY.md`](../SECURITY.md)).
   It is not bit-for-bit reproducible: its base layer takes the current Debian updates at build time. A version may have
   no image of its own, and release tags are not signed.

Each claim is backed by the trust-boundary guards (§3), the secure-design argument (§4), the weakness map
(§5), and the verification evidence (§7) — bounded by the residual risks honestly stated in §6.

---

## 2. Threat model

### 2.1 Assets

| Asset | Where it lives | Why it matters |
|---|---|---|
| **Telemetry integrity** (sensor → anchored record) | `app/services/telemetry_unpacker_service.rb`, firmware sense path; canon [`03_04`](03_04_mruby_Lorenz_Attractor.md), [`05_02`](05_02_Proof_of_Growth_Pipeline.md) | Forged/replayed telemetry inflates `growth_points` → a false number in the leaf the weekly anchor seals (nothing is minted from it since W1). |
| ~~**SCC funds & minting authority**~~ | — | Removed by the W1 cut (2026-12-04, founder verdict «П4 — W1», [`01_03 §4`](01_03_Node_Rulings.md)): no mint path and no `MINTER_ROLE` holder in the backend; the testnet SCC deployments are a dated record until the operator revokes their roles at campaign end ([`05_04`](05_04_Ethereum_L1_State_Anchor.md), standing-authority registry) [⊕ 2026-12-21: no revocation is planned — the roles stand (founder verdict «П4 — договір NaaS» Р3, [`01_03 §4`](01_03_Node_Rulings.md))]. |
| **Cryptographic keys** | LoRa AES (per-device, `firmware/common/`), CoAP AES-256 (Queen Flash), Ed25519 device identity (`HardwareKey`), Rails `master.key`, the weekly anchor's secp256k1 key (ENV); canon [`03_05`](03_05_Hardware_Symmetric_Crypto_and_Security.md), [`03_06`](03_06_Factory_Flashing_and_Key_Provisioning.md) | Key compromise → decrypt history, impersonate device, or write the weekly anchor without authority. |
| **DCI anti-fraud signal** (Lorenz Z) | backend only — `app/services/silken_net/attractor.rb`, for the retired ECB record, until step (5) of the ECB cut ([`00_07`](00_07_Action_Plan_Tracker.md) FW.2); canon [`05_02`](05_02_Proof_of_Growth_Pipeline.md), [`03_04`](03_04_mruby_Lorenz_Attractor.md) | The device computes no Lorenz, so no current firmware feeds this cross-check. ⚠️ (2026-10-05) Even with such frames it holds only while the warm chain holds — it breaks on a lost, duplicated or frost-deferred frame and on a device cold start, and the categorical check never sees a forger who always claims homeostasis ([`03_04 §7.3`](03_04_mruby_Lorenz_Attractor.md), [`00_07`](00_07_Action_Plan_Tracker.md) FW.66). Since the founder verdict of 2026-10-05 (FW.66 leg 1) a categorical mismatch no longer pages: it increments `silkennet_dci_categorical_mismatch_total`, an observation counter; the fraud page keeps its other sources. Since 2026-12-24 that page fires only for frames of a batch that carries a valid Queen signature; the same rejections in an unsigned batch raise a warning, so frames of a gateway with no registered signing key never trigger this page ([`03_05 §2.2`](03_05_Hardware_Symmetric_Crypto_and_Security.md)). Under the ratified branch (Б) the seal is the CCM MIC + the replay bound SEC.40 + QATT + the E.60 raw-record anchor. |
| **Audit-log integrity** | `app/models/audit_log.rb` (per-org SHA-256 hash chain) | A tamper-evident record for forensic reconstruction and dispute resolution. |
| **User credentials & session tokens** | `app/models/user.rb` (Argon2id digest), Rails 8 `generates_token_for` | Theft → impersonation; bounded by hashing + token expiry/invalidation. |

### 2.2 Threat actors & goals

- **LoRa/CoAP MITM** — eavesdrop or forge/replay telemetry on the 868 MHz link or the CoAP backhaul.
- **Hostile host operator** — anyone with root or hypervisor access to the machine running the backend:
  reads `/proc/<pid>/environ`, tampers with the container image or its runtime. Defined by CAPABILITY,
  not by vendor — the capability is identical on a self-managed cloud VM, and naming a specific provider
  here once let the presumption look like a property of that provider rather than of hosting [OPS.37].
- **Replay attacker** — retransmit recorded packets (telemetry or panic) to re-trigger effects.
- ~~**Double-spender**~~ — no mint since the W1 cut; the remaining on-chain write is the weekly anchor (double-anchoring guard, [`05_04`](05_04_Ethereum_L1_State_Anchor.md)).
- **Telemetry forger / DCI fraud** — run hacked firmware or spoof a device to fake growth in the anchored record.
- **Compromised RPC / wrong chain** — point the backend at a testnet or hostile RPC to misdirect the anchor.
- **Credential thief / insider** — exfiltrate the anchor key or issue fake machine tokens.

### 2.3 Attack surfaces

The LoRa radio link · the CoAP backhaul · the public web/API · outbound RPC/oracle calls · the on-chain
contracts · the deploy/supply-chain · physical hardware tamper.

---

## 3. Trust boundaries and their guards

A *trust boundary* is where data or execution changes trust level. The pipeline is
**Soldier → Queen → Rails → chain**, with no on-chain economic gate left (minting — removed by the W1 cut, 2026-12-04, Boundary E; slashing — by the W2 cut, 2026-12-03, Boundary F): the only on-chain write is the weekly anchor. Each boundary names
the guard that enforces it.

### Boundary A — Soldier → Queen (LoRa)
*Crosses:* the encrypted sensor packet (vcap, temp, Δt and its EMA, status, growth_points, diagnostics, DID).
*Trust shift:* untrusted device output → gateway buffer.
*Guards:*
- **AES-128 link encryption** — authenticated AES-128-**CCM** (8-byte MIC + 24-bit monotonic Frame
  Counter) is the only telemetry format in the firmware source since 2026-12-28; it has not run on
  silicon yet, and the bench attestation gates a radio node going to the field. The server accepts it
  behind `TELEMETRY_CCM_ENABLED` until step (5) of the ECB cut. Cluster control frames stay AES-128-ECB. Canon [`03_05`](03_05_Hardware_Symmetric_Crypto_and_Security.md),
  `firmware/common/lora_ccm.h`.
- **Two-key model (FW.2 gate (в), 2026-07-03)** — the telemetry/panic CCM uplink rides a
  **per-device session key** (HKDF, so a node compromise cannot forge a neighbour's record), while the
  control-plane (downlink broadcast + `0x55`/`0x56` requests) rides a deliberate **per-cluster KEYB**
  (broadcast is structurally one-key; per-cluster isolation). Honest residual: a compromised node
  exposes the cluster's control-plane; OTA images stay separately authenticated by the cluster's
  Ed25519 seal (dual-gate) — the node holds only the public key, so an extracted node cannot sign a
  contract (FW.23, since 2026-10-06; the earlier symmetric K_ota HMAC key sat on every node).
  Canon [`03_05 §3.1`](03_05_Hardware_Symmetric_Crypto_and_Security.md), [`03_06`](03_06_Factory_Flashing_and_Key_Provisioning.md).
- **Replay protection** — CCM Frame Counter + a backend sliding replay window per (DID, key epoch) in Postgres with no expiry (SEC.40, since 2026-10-05; before that a 25 h cache window); a panic
  frame rides the same counter. The server still keeps the panic nonce of the retired ECB frame (an atomic Postgres
  unique insert, SEC.10 · SEC.39) until step (5). Honest residual: the window
  rejects a frame it has already accepted or one older than itself; a recording of a genuine frame that never reached
  the server (wiped in the Queen's cache, lost in an uplink outage) is admitted as backlog, with no alert, so an old
  reading can pass for the current one ([`03_02 §2`](03_02_Queen_Gateway_Firmware.md)). Canon [`03_05`](03_05_Hardware_Symmetric_Crypto_and_Security.md),
  [`05_02`](05_02_Proof_of_Growth_Pipeline.md).
- **Sanity bounds + DCI** — `TelemetryUnpackerService#valid_sensor_data?` rejects out-of-range ADC/temp;
  on the ECB path `check_z_divergence!` counts a device whose categorical status disagrees with the
  backend recomputation (DCI, SEC.11 in [`05_02`](05_02_Proof_of_Growth_Pipeline.md)) — an observation with its
  own counter, not a rejection (FW.66 leg 1); the CCM path carries no Lorenz (FW.66 (Б)) and rests on the
  CCM MIC and the SEC.40 replay window. ⚠️ Neither stops a forger who holds the device key: that residual is
  bounded only by the 5-bit GP cap (the E.64 per-tree credit cap left with the wallet in the W1 cut). The server-side GP recompute (FW.66 (Б),
  `ccm_growth_points`) does NOT bound it: a key-holder picks the EMA field and claims the matching maximum;
  the recompute ties the claim to that field, so it catches a foreign contract on genuine firmware, not a forger.

### Boundary B — Queen → Rails (CoAP)
*Crosses:* an AES-256-CBC batch of per-device-encrypted records.
*Trust shift:* gateway buffer → persisted, auditable backend state.
*Guards:*
- **AES-256-CBC transport** with a per-batch random (HRNG) IV ([`03_05`](03_05_Hardware_Symmetric_Crypto_and_Security.md)).
- **Machine-to-machine auth** — `app/controllers/api/v1/m2m_auth_controller.rb`: gateway authenticates with
  an Ed25519 signature; a `SETNX` nonce + timestamp window blocks replay.
- **L1 gateway attestation** — Ed25519 batch signature verified against the `HardwareKey` registry
  (`firmware/common/queen_attest.h`).
- **L1 device-event channel** — the separate `PUT device/event/<uid>` (SEC.21 canary-trip) crosses the same
  boundary under its OWN Ed25519 gateway signature (domain tag `SLKN-QEVT1`, distinct from the batch's
  `SLKN-QATT2`), verified by `DeviceEventWorker` against the same `HardwareKey.ed25519_public_key_hex` registry —
  Rails never touches a LoRa key here ([`03_05 §2.2а`](03_05_Hardware_Symmetric_Crypto_and_Security.md)). Trust
  L1-observational: the event never moves the money-path.
- **KENOSIS ingestion boundary** — `TelemetryLog` carries no ActiveRecord validations by design; the single
  validation home is `valid_sensor_data?` in the unpacker service (`CLAUDE.md`,
  [`05_02`](05_02_Proof_of_Growth_Pipeline.md)).

### Boundary C — Telemetry → integrity check and anchored record
*Crosses:* the decoded frame fields + DID.
*Trust shift:* backend-unpacked data → a record committed by the weekly L1 anchor once its contract is deployed
([`05_04`](05_04_Ethereum_L1_State_Anchor.md)). The IoTeX W3bstream verification leg — never activated (no
endpoint provisioned) — was removed by the W5 cut ([`00_07`](00_07_Action_Plan_Tracker.md) DOC-T.131); no
third party has attested the telemetry.
*Guard, for the retired ECB record only:* **Dual-Computation Integrity** — the backend (`SilkenNet::Attractor`, IEEE-754
double; constants owned in [`03_04`](03_04_mruby_Lorenz_Attractor.md)) recomputes Z and compares the status the record
claims; the device itself has computed no Lorenz since 2026-12-28. A divergence was meant to flag tampering — ⚠️ measured blind to the homeostasis forger (FW.66 leg 1, 2026-10-05): it woke honest trees with a desynchronised chain and never a forger who always claims homeostasis, so it now feeds its own counter, not the fraud P0; under the ratified branch (Б) Lorenz has left the device, and for a CCM frame this boundary is guarded by the CCM MIC + the replay bound SEC.40 + QATT + the E.60 raw-record anchor — ⚠️ leaf v2 landed 2026-10-11 (FW.66 S8) and commits to the IDENTITY of the raw CCM air frame, not to a measurement: the frame is ciphertext under a session key the ratchet destroys, so its MIC and contents are checkable only by the key holder while that key lives. Since FW.66 S8b (ratified 2026-10-11) the v2 leaf also carries what the server DERIVED from the frame — the EMA input of the points formula (the server's statement) and the frame's points before weighting (0 or the v2 formula of that input, frozen with the leaf version; their consistency is checked offline, not the input) — plus the sha256 of the Queen-signed QATT envelope of its batch; the lineage bundle carries those envelopes and the offline verifier checks their Ed25519 signatures (strict, S < L — SEC.43) under a key whose registration is recorded in the org AuditLog chain (the weekly anchor's leaf0 seals the heads of ALL AuditLog chains, and the bundle carries the path from its own organization's head — ARCH.122). The measurement itself stays issuer-asserted (the issuer holds the session keys), and since DOC-T.131 the bundle carries no tx amounts — it is built from anchor windows, not mints (the family coefficient and the E.64 bucket that turned leaf points into an amount sat outside the leaf and left with the wallet in the W1 cut) (DCI, SEC.11 in
[`05_02`](05_02_Proof_of_Growth_Pipeline.md)). Per-device signing strengthens along the trust-origin ladder
(L0 custodial → L1 gateway → L2 secure-element device; since 2026-12-09 the secure-element family is open, SE05x a candidate — [`03_05 §3.7`](03_05_Hardware_Symmetric_Crypto_and_Security.md)).

### Boundary D — Chainlink callback → minting trigger (removed)
*Removed by the W5 cut* (`da4e3acae`, [`00_07`](00_07_Action_Plan_Tracker.md) DOC-T.131): the callback endpoint,
its route, throttle and HMAC check are gone, and Path 1 entered minting only through it — so this boundary
no longer exists. Its guards' code is on the restore tag `pre-web3-cut-2026-11-30`; the inbound-webhook HMAC
pattern lives on in `app/controllers/api/v1/helium_sos_controller.rb` (the Queen's SOS beacon webhook).

### Boundary E — Minting gate — removed (W1, 2026-12-04)
The Polygon mint of SCC, its guard clauses (beneficiary KYC, the dead Path 1 guard, the compromised-DID
skip), the wallet and the `BlockchainTransaction` state machine with its `manual_review` double-spend guard
were removed from the backend by the W1 cut (founder verdict «П4 — W1», [`01_03 §4`](01_03_Node_Rulings.md)); body — tag
`pre-w1-cut-2026-12-04`. No backend path issues a token today. The SCC and Timelock contracts left the repo;
the testnet deployments are a dated record whose `MINTER_ROLE`/`SLASHER_ROLE` the operator revokes through the
Timelock at campaign end (canon [`05_04`](05_04_Ethereum_L1_State_Anchor.md), standing-authority registry) [⊕ 2026-12-21: no revocation is planned — the roles stand (founder verdict «П4 — договір NaaS» Р3, [`01_03 §4`](01_03_Node_Rulings.md))].

### Boundary F — Slashing gate — removed (W2, 2026-12-03)
The slashing verdict, its positive-A-evidence gate and the burn executor (`BlockchainBurningService`,
`Slashing::CauseEvidence`) were removed from the backend by the W2 cut (founder verdict «П4 — W2»,
[`01_03 §4`](01_03_Node_Rulings.md)); body — tag `pre-w2-cut-2026-12-03`. No backend path
reaches an irreversible burn today. The SCC contract with `slash()`/`slashUpTo()` left the repo with the W1 cut; on the
testnet deployments `SLASHER_ROLE` stays until the operator revokes it (canon [`05_04`](05_04_Ethereum_L1_State_Anchor.md)) [⊕ 2026-12-21: no revocation is planned — the roles stand (founder verdict «П4 — договір NaaS» Р3, [`01_03 §4`](01_03_Node_Rulings.md))]; the principle «do not punish the victim» lives in
[`05_05 §1`](05_05_Slashing_and_Risk_Policy.md).
---

## 4. Secure-design principles applied (Saltzer–Schroeder)

The principles are implemented in code, not just asserted. This is summarized here and detailed (with the
exact crypto modes and the deployment hardening) in `SECURITY.md` and canon
[`03_05`](03_05_Hardware_Symmetric_Crypto_and_Security.md):

- **Fail-safe / deny-by-default** — no economic gate is left to fail safe (the minting gate, §3 E, was removed by W1; the slashing gate, §3 F, by W2);
  in production `WEB3_STRICT_MODE` turns missing security config into a hard failure rather than a silent
  fallback; `Security::Web3NetworkGuard` refuses to boot against an RPC that contradicts the slot's
  DECLARED chain family (`WEB3_CHAIN_ENV`, absent → `mainnet`) — mainnet refuses a testnet endpoint,
  a testnet slot refuses a mainnet one, so neither value is a relaxation [OPS.37].
- **Complete mediation** — tenant isolation is enforced *inside the query*
  (`acting_organization!.trees.find(...)`), so a foreign record never materialises; Pundit policies
  (`app/policies/`) cover the predicate surfaces (funds, PII) and role gates guard the
  API base controller; thin controllers and AASM state machines make state changes non-bypassable.
- **Least privilege / separation of privilege** — on-chain roles gated by `onlyRole(...)`; the weekly
  anchor's admin is a keyless address from deployment, and the backend holds only the anchor's signing key (the SCC
  contract, its `SilkenTimelock` and the minter key were removed by the W1 cut, 2026-12-04). (The on-chain DAO and its flash-loan defense,
  E.35, were removed by the W4 cut, 2026-12-03.)
- **Defense in depth** — anomaly/tamper telemetry carries zero growth points in *both* firmware and backend;
  no MD5, DES or RC4, and SHA-1 only inside HMAC for one-time login codes (TOTP, RFC 6238). The one weak mode is
  AES-128-ECB without a MAC: the cluster control frames on the radio link, and the retired telemetry record the
  server still parses by default (§6).
- **Economy of mechanism** — the project's explicit YAGNI "lazy-senior" ladder and Ruthless Pruning
  (`CLAUDE.md`) keep mechanisms minimal; input is validated at trust boundaries.

Secure-by-default deployment (`config/environments/production.rb`): `force_ssl` + HSTS preload, a CSP
with a per-request nonce — **report-only** until `CSP_ENFORCE=true`, so it blocks nothing yet — a full security-header set, and `httponly`/`secure`/`same_site:lax` cookies.

---

## 5. Common implementation weaknesses countered (OWASP Top 10, 2021)

| # | Category | How it is countered | Where |
|---|---|---|---|
| **A01** | Broken Access Control | Tenant scope enforced **inside the query** (`acting_organization!.<assoc>.find`); **Pundit** policies on predicate surfaces (funds/PII) + role gates (`authorize_admin!/forester!`); on-chain **AccessControl** roles (the anchor's admin — a keyless address) | `app/controllers/api/v1/`, `app/policies/`, `app/controllers/api/v1/base_controller.rb`, `contracts/*.sol` |
| **A02** | Cryptographic Failures | **Argon2id** passwords; AES-256-CBC/AES-128-CCM, HMAC-SHA256, HKDF, **Ed25519**; **no MD5/DES/RC4**, SHA-1 only inside TOTP; cluster control frames on the radio are still AES-128-ECB, without a MAC (§6); `force_ssl`+HSTS; secret scrubbing | `app/models/concerns/has_argon2_password.rb`, `config/initializers/{filter_parameter_logging,sentry}.rb` |
| **A03** | Injection | Strong-parameter **allowlists**; ActiveRecord parameterized queries; URI allowlist | `app/controllers/**` |
| **A04** | Insecure Design | Boot-time `Web3NetworkGuard` (the minting guard clauses and the `manual_review` double-spend guard were removed by W1; the positive-A-evidence slashing gate by W2) | `app/services/security/web3_network_guard.rb` |
| **A05** | Security Misconfiguration | Strict **CSP** (nonce, `frame-ancestors 'none'`, `object-src 'none'`); `X-Frame-Options: DENY`, nosniff, Referrer/COOP/CORP/Permissions-Policy; secure cookies; HSTS preload; `RAILS_ALLOWED_HOSTS` | `config/initializers/{content_security_policy,session_store}.rb`, `config/application.rb` (security headers — SEC.35: measured live 2026-09-02, pinned by `spec/requests/security_headers_spec.rb`), `config/environments/production.rb` |
| **A06** | Vulnerable & Outdated Components | **Dependabot** (5 ecosystems), **bundler-audit** + **Brakeman** in CI, **Slither** + **Aderyn**, **OpenSSF Scorecard**, **CodeQL** | `.github/dependabot.yml`, `.github/workflows/{ci,solidity_audit,scorecard}.yml` |
| **A07** | Identification & Auth Failures | **Argon2id**; M2M **Ed25519** + `SETNX` nonce replay guard; one-time **recovery codes**; Rails 8 token expiry/invalidation; login limit per account and network, second-factor limit per account; **Rack::Attack** Fail2Ban on 404s and refused attempts (401) + throttles, each per network (IPv6 /64) or per signed-in session | `app/controllers/api/v1/m2m_auth_controller.rb`, `app/models/user.rb`, `config/initializers/rack_attack.rb` |
| **A08** | Software & Data Integrity | `Marshal.load` guarded by **SHA-256** verification; **audit-log SHA-256 hash chain**; firmware **OTA Ed25519 seal + CRC**; firmware `binary_sha256`; **Sigstore build-provenance** on the release image | `app/services/insight_generator_service.rb`, `app/models/audit_log.rb`, `app/services/ota_packager_service.rb`, `app/services/ota_seal_key_service.rb`, `.github/workflows/mirror-ghcr.yml` |
| **A09** | Logging & Monitoring Failures | Tamper-evident **AuditLog**; Prometheus metrics; **Sentry** with PII disabled + secret scrubbing; `filter_parameters`; Rack::Attack notifications; structured JSON logs | `app/models/audit_log.rb`, `config/initializers/{sentry,filter_parameter_logging,prometheus}.rb` |
| **A10** | SSRF | Open-redirect **referer sanitizer** (scheme + host allowlist); outbound RPC via an ENV-configured connection pool (no caller-supplied URLs) + `Web3NetworkGuard` | `app/controllers/api/v1/locales_controller.rb`, `app/services/web3/rpc_connection_pool.rb` |

---

## 6. Residual risks & assumptions

An assurance case is credible because it states what is **not** yet fully closed. These are tracked in
[`00_07`](00_07_Action_Plan_Tracker.md):

- **AES-128-ECB (no MIC), where it remains.** Telemetry left it in the firmware source on 2026-12-28: the only
  telemetry frame is **AES-128-CCM** (`FW.2`), which has not run on silicon yet; no node with a radio goes to the
  field before the bench attestation. ECB stays in two places. (1) The server still parses the retired telemetry
  record by default until step (5) of the cut: it carries no integrity tag and is bounded only by the sanity
  bounds and a categorical DCI counter. (2) Cluster control frames (`0x9C` time beacon, `0x99`/`0x9B` OTA,
  `0x55`/`0x56`/`0x57` requests and events) are deterministic and unauthenticated, so a whole-block replay is
  possible at the link layer; an OTA image is bounded by its Ed25519 seal, a replayed beacon by the calendar
  guard (SEC.42). Canon [`03_05`](03_05_Hardware_Symmetric_Crypto_and_Security.md).
- **L0-custodial device signing.** Until the per-device hardware key (L2, a secure element — family open since 2026-12-09, SE05x a candidate) is provisioned, device
  attestation is custodial/gateway-level (L1) — the backend is part of the trust base for device identity.
  Roadmap: SE050-MIGRATION in [`00_07`](00_07_Action_Plan_Tracker.md).
- **RDP Level 2** (firmware read-out protection) is **pending** (SEC.2) — physical extraction of a deployed
  MCU is not yet locked out.
- **MFA is a live control since 2026-08-20 (`S6.21`, archived): TOTP (RFC 6238, `rotp`) with
  verify-on-login.** `sessions#create` refuses a session after the password for an `mfa_enabled?`
  account (pending marker, 5-min TTL, JSON gets `401 mfa_required`), the second factor is verified with
  anti-replay (`otp_last_used_at`), recovery codes are consumed exactly once and rotate behind a
  step-up; turning MFA on asks for the account password too, so an unattended session cannot lock
  its owner out. The secret and the recovery codes are AR-encrypted at rest. Residual honestly out of scope: WebAuthn/hardware-key
  is deferred until the first B2B client demands it — TOTP shares the secret with the phone, so a
  phishing-proof factor remains unclaimed.
- **Pre-mainnet.** No PRODUCTION deployment of the application has run yet (infrastructure provisioned 2026-08-31); the staging slot `canopy` has deployed through `kamal deploy` since 2026-09-02 on testnet twins, so the deploy-time guards (`verify-secrets`, force_ssl,
  HSTS) are CI-verified AND exercised live there — not yet on production.
- **External-trust assumptions.** The argument assumes that the chains finalize honestly and that a hostile
  host operator cannot defeat container attestation — defended where code can (signed images, multi-RPC fallback — which, measured, does not yet cascade on a transport-level failure: open
  item INF.22) but not eliminated.
- **Secrets live in a running process on a host we do not physically control (at-rest ≠ runtime).** Anyone with
  root on that host reads `/proc/<pid>/environ`, so at-rest encryption cannot hide a secret that must be live
  in the process. The *unbounded-fraud* keys are being moved out of process memory — EVM signing → GCP-KMS
  remote-signer (`SEC.17`, key never in-process) [⊕ W1, 2026-12-04: the minter key this was for left with the mint;
  the anchor key stays a runtime secret in process]; `PROVISIONING_MASTER_KEY` (the HKDF root that derives every
  device key — higher blast-radius than any chain key; on compromise the derived Lorenz seed breaks the DCI
  anti-fraud invariant for the whole flashed fleet until an SWD re-flash) → GCP-KMS-MAC + an Expand-only KDF
  (firmware-coordinated; trigger in `SEC.22` — "pre-mainnet" until W1). **`RAILS_MASTER_KEY` belongs in the same sentence:** it unlocks the
  credentials vault and — via the entangled `secret_key_base` ([`06_04 §5.2`](06_04_Secrets_Checklist.md)) —
  forges sessions and every `generates_token_for` token; its *runtime* need was dissolved on 2026-09-02 (Phase-2 shipped: no process carries it; the vault holds only `secret_key_base`, which travels as its own secret — so the irreplaceable key is now `SECRET_KEY_BASE`)
  (credentials→ENV shipped 2026-07; the Phase-2 drop shipped 2026-09-02 — `SEC.22`), and both master keys are effectively
  un-rotatable today. Until those land they are provider-visible; bounded-blast operational credentials
  (`REDIS_URL`, the DB-access credential, per-vendor API keys, the webhook HMAC secret) stay resident by design.
  ⊕ [DOC-T.131 · W5, 2026-11-30] The Solana rail is cut, so the key below no longer exists; the verdict is
  kept as the grounds that wake with the rail if it ever returns (its float instrument and its name in
  `anchor_coap_env_spec` left with it).
  **The Solana Ed25519 payout key sat deliberately in the bounded-blast class, not the KMS class — a
  ratified won't-do (⚖️ founder 2026-08-29, `SEC.22`), grounded in construction, not deferral:** it is not a
  mint authority — it authorizes SPL transfers from a pre-funded ATA, so the blast ceiling equals the wallet
  FLOAT (≈0.01–0.02 USDC per event), not the emission; both named alternatives measured WORSE — Vault-Transit
  adds a new Art.28 vendor plus a network call on an otherwise offline in-process hot path while the secret
  merely moves one level (the Vault token lives in the same `/proc/environ`), and pinning the key to the
  Ingress Anchor would CONCENTRATE a money key next to the master key on a deploy-SA host while reversing a
  HARD-gated invariant (`anchor_coap_env_spec` forbade it by name). The KMS path ([`06_04 §5.5`](06_04_Secrets_Checklist.md)) is
  secp256k1-only by construction and does not reach Ed25519. The float was measured, not assumed, by
  `silkennet_payout_float_balance` (declared diagnostic tier) until the W5 cut removed it with the key.
  ⚠️ [OPS.37] Retiring the decentralized-compute target did NOT close this residual, and saying so matters:
  the earlier wording blamed one platform's lack of Workload Identity Federation, which reads as if a different
  host would fix it. It would not — on a self-managed VM the same variables sit in the same container environ,
  readable by the same root. What the cut DID close is narrower and real: the one long-lived service-account
  key that existed only to authenticate from outside the VPC no longer exists anywhere in the tree. The third at-rest copy in the GCS Terraform-state bucket is now
  CMEK-sealed with public-access-prevention and a deliberately short 10-version/30-day retention
  ([`06_04 §5.6`](06_04_Secrets_Checklist.md), 2026-07-10). Rotation-on-compromise runbooks for the two master
  keys are **written** — an ordered-degradation playbook, honest that neither key rotates cleanly →
  [`06_04 §5.8`](06_04_Secrets_Checklist.md). Program + phasing: `SEC.22`
  ([`00_07`](00_07_Action_Plan_Tracker.md)); mechanism → [`06_04 §5.6`](06_04_Secrets_Checklist.md).

---

## 7. Verification & evidence

The claims above are backed by enforced, automated evidence — not by assertion:

- **Tests.** RSpec with a hard SimpleCov gate (line 99% / branch 98%, plus per-group floors); Foundry
  tests of the anchor contract and its deploy script (`testRevert_cannotRemoveLastAdmin`,
  `test_anchor_adminIsBurnAddressOnly`); the firmware host suite run additionally under
  **AddressSanitizer + UndefinedBehaviorSanitizer** on every CI run.
- **Static analysis (SAST).** Brakeman (Rails) and cppcheck (firmware C) run in `ci.yml`, whose
  `CI passed` aggregate is a merge-required branch-protection check on `main` — a finding blocks the
  merge; cppcheck's MISRA C:2012 addon is opt-in and advisory, not part of the gate. Slither + Aderyn
  (Solidity, fail-on-high) run on the anchor contract (the symbolic proofs and the invariant/Medusa fuzzing were
  SCC-only and left with it in the W1 cut) in the separate `solidity_audit.yml`, whose **`Solidity passed` aggregate is a merge-required
  branch-protection check on `main`** (OPS.15, landed 2026-07-19) — each job also fails on its own
  findings, and a red audit now physically blocks the merge. CodeQL (default setup, 6 languages) and
  OpenSSF Scorecard report findings without being merge-required. The exact required-check surface (all
  **8** deterministic PR-gates — `CI passed` + `Docs passed` + `Solidity passed` + `DCO passed` + the
  CAD/ML/In-silico/IaC smoke aggregates) → [`06_07 §2`](06_07_CICD_and_Runbook_Index.md).
- **Composition analysis (SCA).** Dependabot (weekly), bundler-audit (every CI), OpenSSF Scorecard (weekly).
- **Repository history — audited, and the verdict is CLEAN** [SEC.22]. `config/master.key` was **never
  committed** (it is gitignored from the initial commit), so no rotation is owed for a historical leak;
  and `config/credentials.yml.enc` being public in a public repo is **safe by design** — it is the
  ciphertext, useless without the key that never entered history. ⚠️ Recorded here rather than left as a
  working note, because this is the kind of verdict a reader will otherwise re-derive under time
  pressure: "is our git history clean?" is asked exactly once, during an incident. ⊥ Its bound: this is a
  statement about HISTORY, not about runtime — the runtime exposure it does **not** cover (`/proc/<pid>/environ`
  readable by anyone with root, hence credentials→ENV rather than a vault-only model) is §6's
  `at-rest ≠ runtime` entry and the reason the Phase-2 drop of `RAILS_MASTER_KEY` exists at all.
- **Supply chain.** Sigstore-signed SLSA build-provenance on the released container — verifiable per
  `SECURITY.md` ("Verifying release artifacts").
- **This badge.** The OpenSSF Best Practices criteria (`crypto_*`, `input_validation`, `hardening`,
  `static_analysis_*`, `dynamic_analysis_*`, `signed_releases`, `implement_secure_design`) corroborate
  individual claims here — except `crypto_working`, which is not met while the server still parses the
  AES-128-ECB telemetry record by default and the CCM path has not run on silicon (above); since 2026-12-28 the entry is therefore in progress, not silver.

---

## References (canonical homes — one-home)

- `SECURITY.md` — vulnerability reporting, scope, known limitations, release-artifact verification.
- [`03_05`](03_05_Hardware_Symmetric_Crypto_and_Security.md) — AES modes, key management, IV, SE050, PQC roadmap.
- [`03_06`](03_06_Factory_Flashing_and_Key_Provisioning.md) — per-device key derivation.
- [`05_02`](05_02_Proof_of_Growth_Pipeline.md) — residual page after the W1 cut (the mint step removed): telemetry → verification, DCI (SEC.11), replay (SEC.10), the anchored leaf formula (§E.60).
- [`05_04 §11`](05_04_Ethereum_L1_State_Anchor.md) — the standing-authority registry (the anchor rows; the testnet set as a dated paragraph), the contract audit roadmap and the solc home, moved there from the dissolved `05_03` (2026-12-21).
- [`05_05`](05_05_Slashing_and_Risk_Policy.md) — residual page after the W2 cut (slashing and its gate removed; insurance — W3): «do not punish the victim», the fabrication taxonomy, Field Audit, ground-truth protocol.
- [`06_07` — CICD and Runbook Index](06_07_CICD_and_Runbook_Index.md) — supply-chain hardening (IaC policy); CI/CD inventory in [`06_07`](06_07_CICD_and_Runbook_Index.md).
- [`00_07`](00_07_Action_Plan_Tracker.md) — open `SEC.*` / `FW.*` items and their status.
