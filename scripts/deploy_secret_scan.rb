#!/usr/bin/env ruby
# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# Deploy-secret scan (CI: ci.yml). Never-drift invariants over the Kamal chain + the
# Ingress Anchor coap.env heredoc, so the secrets-at-rest latch cannot silently come undone:
#   A. No real secret LITERAL committed on any env surface — a secret-named var must stay a
#      REQUIRED_SECRET_NOT_SET placeholder, a shell reference ($VAR), or a ${terraform} interp.
#      A committed key on a PUBLIC repo is an irreversible leak.
#      In the two secrets files EVERY line is judged, and verbatim (`references` below): it reads the
#      variable of its own name, the overlay — that name's CANOPY_* twin. A foreign name on the right is
#      an alias, and B judges NAMES: a signing key renamed there would reach every role unseen.
#   B. The money-signing set is JOB-ONLY — never on the internet-facing web/coap surface,
#      and never in the GLOBAL env.secret. Security::Web3NetworkGuard enforces PRESENCE in the
#      signer process at runtime; this is the CI gate on PLACEMENT.
#      🔴 The global half has no ancestor and is the sharper one: the retired Akash SDL gave
#      every service its own env block with no shared bucket, but Kamal's top-level env.secret
#      is INHERITED BY EVERY ROLE (config/deploy.yml names `coap` as a role with no override).
#      So retargeting this gate off the SDL made it judge MORE, not less [OPS.37].
#   B2. The retired ORACLE_PRIVATE_KEY [INF.22] must not resurface as a STRUCTURAL key
#      (a key/name, never a grep — the name legitimately appears in prose comments).
#   B3. config/deploy.canopy.yml must not INHERIT the base `job` role's signing set. Kamal's
#      destination deep_merge REPLACES an array but UNIONS hash keys, so a bare hash `servers:`
#      would silently inherit the base `job` role — signing set included — into a leg whose secrets
#      are production-scoped → present-empty inject → Web3NetworkGuard raise on boot. This is
#      the one live Kamal instance of the "role declared but not where you think" class that
#      the retired sdl_consistency_check carried [OPS.37].
#      ✅ NARROWED TO ITS OWN GROUND 2026-09-02 (⚖️ founder, 00_07 OPS.37 — keys first, then the
#      role): until then the rule banned the HASH FORM outright, and declared that ceiling
#      itself. Two shapes are legal now — the ARRAY form (web-only canopy), or a HASH whose
#      `servers.job.env.secret` is an OWN array EXACTLY equal to the signing set (an own array
#      replaces the inherited one, and those names are what B4 remaps from the CANOPY_*
#      twins) with the inherited `coap` role neutralised (`hosts: []`, never a second 5683/udp
#      publisher on the shared host).
#   B4. .kamal/secrets.canopy must remap EVERY shared external resource from its CANOPY_* twin
#      with a LOUD placeholder fallback — NEVER a silent fall-through to the production name.
#      🔴 The fallback's FORM is `$(printf '%s' "\${TWIN:-MARKER}")`, not `${TWIN:-MARKER}`: this
#      gate blessed the bare form twice (08-31, 09-02) reading it as TEXT, and Kamal's Dotenv
#      parser shipped `<value>:-MARKER}` on the first boot. B5 below forbids the bare form; the
#      parser-executed proof is spec/deploy/kamal_secrets_parse_spec.rb — a text gate cannot be it.
#   B5. No bare `${VAR:-…}` / `${VAR:=…}` in either shell-form secrets file (the anchor heredoc is
#      terraform-interpolated and exempt). The same defect delivered RAILS_MASTER_KEY as `<key>:-}`.
#      Carried by A's verbatim rule.
#      REDIS_URL first (2026-08-31: canopy talking to PRODUCTION Redis); the RPC quartet
#      ALCHEMY_POLYGON / ALCHEMY_ETHEREUM / SOLANA / CELO joined 2026-09-02 [INF.27 move (2)]
#      (Solana and Celo left with their rails — DOC-T.131 · W5; two RPC names remain):
#      a testnet slot handed a mainnet endpoint is what the chain axis REFUSES, and a refusal
#      is a detector, not an isolation — this overlay is the isolation. Structural, not
#      CI-only: a local `kamal deploy -d canopy` resolves secrets from the operator's own
#      shell, so the overlay is the only thing standing in that path.
#   D. No present-empty env (`VAR=` / `VAR:` with a blank value). Present-but-empty is worse
#      than absent: it silences autodetect/derive (RELEASE_VERSION→Sentry, REDIS_URL→Kredis,
#      PROMETHEUS_AUTH→known-value bypass) — the recurring B1 class that cost a 4-month block.
#   C. The two IGNORE files keep secret material out of the two public places it must never
#      reach: `.dockerignore` → the PUBLIC GHCR image, `.gitignore` → the PUBLIC git history.
#      The pair is deliberate, not redundant — the docker build context IS the workspace, so
#      one stops the IMAGE and the other stops the COMMIT, and neither implies the other.
#      🔴 `.gitignore` joined on 2026-09-01 [S1.1]: its `gha-creds-*.json` rule guards the LIVE
#      WIF credential that `google-github-actions/auth` writes INTO the workspace, and it had
#      no carrier at all — the tracker leg named only the .dockerignore half.
#
# Surfaces (post-OPS.37 — the Akash SDL is gone; the Kamal chain is the primary runtime):
#   config/deploy.yml · config/deploy.canopy.yml · .kamal/secrets* ·
#   terraform/compute.tf COAP_ENV heredoc · .dockerignore · .gitignore.
#   ⚠️ Every subject here must appear in BOTH triggers — the `alloy` path-filter in ci.yml and
#   the pattern in .githooks/pre-push — or the gate does not run on the diff it guards (four of
#   five sat unwatched until 2026-08-30). 🔴 The relation is ⊆, NOT ≡, and the earlier wording
#   said ≡: the triggers legitimately carry MORE (`deploy/**`, `Dockerfile`, and — ci only — the
#   script itself), so a reader dutifully "restoring equality" would delete live trigger paths.
#   The heredoc's PRESENCE contract lives in
#   spec/deploy/anchor_coap_env_spec.rb (which names must/mustn't be there); only the FORM OF
#   VALUES is judged here — deliberately two predicates over one heredoc, found the same way.
#
# ⚠️ Declared vacuum: invariant A over YAML env.clear currently has ZERO subjects (no
# secret-named var lives in a clear block). It is a standing guardrail against a future
# env.clear secret, NOT coverage — do not read its green as "clear blocks were checked".
# SUBJECT_FLOOR below guards the non-vacuous half: a broken text parse returns an empty set
# and prints ✓ (guard-craft #47).

# ✅ MUTATION-VERIFIED 2026-08-29 against the RETARGETED subject set, all invariants isolated
# (the pre-OPS.37 marker was deliberately dropped with the surface it proved — a mutation
# proof over a dead input is the most expensive form of a lying gate):
#   A/shell   literal instead of $VAR in secrets-common      → RED naming file+var+truncated value
#   A/interp  literal instead of the placeholder in COAP_ENV → RED
#   B/global  signing set member added to the GLOBAL env.secret  → RED (the new, sharper half)
#   B/missing signing set member removed from servers.job        → RED naming the member
#   B2        ORACLE_PRIVATE_KEY as a structural key         → RED
#   B3        canopy servers: array → hash                   → RED
#   D ×2      present-empty in COAP_ENV and in env.clear     → RED
#   C/docker  gha-creds-*.json removed from .dockerignore  → RED naming file+pattern
#   C/git     gha-creds-*.json removed from .gitignore     → RED, and with a DIFFERENT cost
#             sentence ("a live WIF credential becomes committable") — the two halves fail
#             for different reasons and must not read alike
#   C/negate  `!gha-creds-run.json` appended to .gitignore → RED naming the negation
#   C/legacy×3 each ORIGINAL pattern removed in turn from .dockerignore → RED naming that
#             pattern (credentials.yml.enc · master.key · credentials/*.key)
# All fourteen reverted byte-identically; the gate was GREEN before and after each.
# ⚠️ The banner date covers the FIRST EIGHT rows only. 🔴 And this summary stood MID-TABLE
# saying "eleven" while three more rows sat below it, because the legacy trio was appended
# after it — head corrected, tail left asserting the old count, in a file whose entire subject
# is drift. Caught by adversarial review: a mutation table is prose, and nothing counts its rows.
# ⊕ Every C row is dated 2026-09-01 and they are the FIRST this invariant ever had: C shipped
# with no mutation proof at all, so its green had never been shown to be discriminating on ANY
# branch. Adding a member was the occasion, not the reason — the three legacy patterns were
# proved in the same pass rather than left as a documented gap, which would have been a
# self-negating note in a file whose whole subject is drift.
#
# ⊕ B4 entered THIS RECORD on 2026-08-31, and the gap is the instructive part: the check was
# implemented (below) and cited by name from the tracker, but appeared in neither the roster
# above nor the table — i.e. what lagged was the gate's own SELF-DESCRIPTION, which no gate
# can see. A reader following the tracker to "invariant B4" found the label only by luck.
# Mutated on both branches that day:
#   B4/fallback  secrets.canopy REDIS_URL → ${REDIS_URL}        → RED naming file + value
#   B4/absent    the REDIS_URL line deleted outright            → RED naming the inheritance
# Both reverted byte-identically (`git diff --quiet`); GREEN before and after.
# ⊕ B4 widened to the RPC quartet 2026-09-02 [INF.27 move (2)] and mutated the same day, on
# the NEW members rather than on Redis again (a proof on the old member says nothing about
# the loop that now judges five):
#   B4/rpc-absent   the SOLANA_RPC_URL remap deleted outright        → RED naming the inheritance
# ⊕ B3 NARROWED 2026-09-02 [OPS.37] to admit canopy's own job role, and re-proved on the new
# shape (one battery, each mutation restored byte-identically — md5 of all three files equal
# before and after; the old "array → hash" row above is superseded by these):
#   B3/coap-hosts   canopy `coap.hosts: []` → `[silken-net-app]`             → RED naming the second 5683/udp publisher
#   B3/extra-name   `HADRON_API_KEY` appended to canopy job.env.secret        → RED naming EXACTLY the signing set
#   B3/no-own-array canopy job `env.secret` key renamed (inherits the base)   → RED naming "without an OWN"
#   B4/signer       the ORACLE_MINTER_PRIVATE_KEY remap deleted from overlay  → RED naming the inheritance
#                   (minter left with W1 — reproduce on ETHEREUM_ANCHOR_PRIVATE_KEY)
#   B4/rpc-fallback CELO_RPC_URL rewritten to ${CELO_RPC_URL}       → RED naming file + value
#     (⊕ CELO_RPC_URL and SOLANA_RPC_URL left with the W5 cut, ALCHEMY_POLYGON_RPC_URL with W1 —
#     reproduce on ALCHEMY_ETHEREUM_RPC_URL)
# Both restored byte-identically (`cmp`); GREEN before and after.
# ⊕ 2026-09-02 (second pass, after the first canopy boot): B4's accepted FORM changed and B5 was
# born, both mutated on the live files:
#   B5/bare-default  REDIS_URL restored to ${CANOPY_REDIS_URL:-…}          → RED naming the form
#   A/literal-printf RAILS_MASTER_KEY → $(printf '%s' "deadbeef")           → RED naming A
#   B4/rpc-absent    SOLANA_RPC_URL remap deleted (re-run on the new form) → RED naming the inheritance
# All restored byte-identically (`cmp`); GREEN before and after.
# ⊕ [DOC-T.131 · W5] 2026-11-30, after the Solana cut took the member both B4/rpc-absent rows
# proved on: the same loop re-proved on a LIVE member, plus the floor on the new population —
#   B4/rpc-absent    ALCHEMY_POLYGON_RPC_URL remap deleted from the overlay  → RED naming the inheritance
#                   (Polygon left with W1 — reproduce on ALCHEMY_ETHEREUM_RPC_URL)
#   floor/one-file   every assignment in secrets.canopy dropped (26 < 31)    → RED naming the collapse
# Both restored byte-identically (`cmp`); GREEN before and after.
# ⊕ F and F2 got their FIRST mutation rows on 2026-09-06 [DEPLOY-1] — F had shipped 09-02 and
# F2 earlier the same day, so the two invariants standing between a provider key and a PUBLIC repo
# had never been shown to discriminate on ANY branch. Same shape as the C row above, and found
# by asking the closing-sweep question of 00_08 §4 about a gate we had just built.
# The battery also RE-AIMED F2: it had inherited F's KEYED_URL, whose `/vN/` branch is earned
# over bare-hostname RPC slots (all ten measured) and fires FALSELY over an ordinary versioned
# API — telling the author to move a NON-secret into env.secret.
#   F2/keyed-hex     THE_GRAPH_API_URL → gateway.thegraph.com/api/<32-hex>/…  → RED naming file+var
#   F2/keyed-path    → alchemy.com/v2/<22-char key>                           → RED
#   F2/keyed-param   → …/graphql?api_key=…                                    → RED
#   F2/keyless-vN    → api.example/v1/subgraphs/name/silkennet                → GREEN — the narrowing
#                      itself, A/B'd on the ARTEFACT: the pre-09-06 script exits 1 here, this one 0
#   F2/keyless-host  → silkennet-amoy-gateway-prod.example.com/query/latest   → GREEN (long HOST)
#   F/fallback-keyed POLYGON_RPC_URL_FALLBACK_1 → alchemy.com/v2/<key>        → RED naming ARCH.114
# All restored byte-identically (`cmp`); the gate was GREEN before and after each.
# SUBJECT_FLOOR proved itself organically the same day: a z-after-(.*) parser bug collapsed the
# set to 0 and the floor, not a human, caught the would-be green over an empty set.
# Форми запису секрету (аліас, плоский env, tags, `export`, пробіли, «ІМʼЯ: значення») доводять не рядки
# тут, а прогін: spec/deploy/deploy_secret_scan_spec.rb.

require "yaml"

KAMAL_BASE   = "config/deploy.yml"
KAMAL_CANOPY = "config/deploy.canopy.yml"
SECRETS_FILE = ".kamal/secrets-common"
# Destination overlay: Kamal reads secrets-common + secrets.<dest>, dest wins.
# Carries canopy's Redis isolation (REDIS_URL ← $CANOPY_REDIS_URL) — see B4.
SECRETS_CANOPY = ".kamal/secrets.canopy"
ANCHOR_TF    = "terraform/compute.tf" # COAP_ENV heredoc — the anchor daemon's env surface

# Secret-bearing var-name suffixes. `_SECRET` subsumes `_HMAC_SECRET`/`_WEBHOOK_SECRET`;
# `_BASE64` catches base64-wrapped keys; `_RPC_URL`/`REDIS_URL` embed provider keys /
# passwords in the URL; `_TOKEN`/`_API_KEY` cover Grafana/service tokens.
SECRET_NAME = /(_KEY|_KEYPAIR|SECRET_KEY_BASE|_SECRET|_PASSWORD|_TOKEN|_BASE64|_DSN|_RPC_URL|REDIS_URL|_DERIVATION_SALT)\z/
PLACEHOLDER = "REQUIRED_SECRET_NOT_SET"
# F — keyless-literal shape [ARCH.114, 2026-09-02]. The RPC fallback slots are `env.clear`
# LITERALS by design (keyless PublicNode/dRPC), and their names end in `_FALLBACK_N`, which
# SECRET_NAME's `_RPC_URL\z` anchor does not see — so a KEYED URL committed under one of them
# is a leaked secret that invariant A cannot flag. F judges the SHAPE of those values: a
# `/vN/` path segment, a 32+-hex run, or an api-key query param reads as keyed → RED. A keyed
# fallback belongs in env.secret under a `_RPC_URL`-suffixed name. 🔒 Ceiling: shape only —
# a vendor that keys by hostname (`<key>.provider.com`) passes; the guard's chain axis and
# the pool's ⛔ «not the same vendor twice» are the other two legs, not this one.
FALLBACK_NAME = /_RPC_URL_FALLBACK_\d+\z/
KEYED_URL     = %r{/v\d+/|[0-9a-fA-F]{32}|[?&](?:api_?key|token|key)=}
# F2's own shape test — deliberately NOT F's, because the same regex answers OPPOSITELY on
# the two populations [DEPLOY-1, measured 2026-09-06]. F ranges over *_RPC_URL_FALLBACK_N,
# whose ten live values are BARE HOSTNAMES with no path at all, so any `/vN/` there is
# anomalous and KEYED_URL's breadth is earned. F2 ranges over ANY bare *_URL, where `/v1/`
# is an ordinary API-version segment: `https://api.example.com/v1/status` is keyless and
# correct, and RED under the inherited form — with a message telling the author to move a
# NON-secret into env.secret. A gate whose first correct use is a false accusation gets
# weakened, not obeyed. So F2 asks what actually marks a KEY: an api-key query param, or a
# long opaque token in the PATH — the host is stripped first, because a long hostname
# (`silkennet-amoy-gateway-prod.example.com`) is legitimate and would otherwise red.
# 🔒 Declared ceiling, both directions measured before shipping: a key SHORTER than
# KEY_MIN_LEN passes, and a long opaque NON-secret (an IPFS CID in a path) reds. Against the
# four real leak shapes — Graph decentralised (32-hex), Alchemy /v2/<key>, Infura /v3/<key>,
# ?api_key= — all four RED; against five keyless shapes — versioned API, keyless graph /v1/,
# long hostname, public RPC, CARTO tile template — all five green.
KEY_MIN_LEN   = 20
KEYED_PARAM   = /[?&](?:api_?key|token|key)=/i
OPAQUE_TOKEN  = /\A[A-Za-z0-9_-]+\z/

def keyed_url_value?(value)
  tail = value.to_s.sub(%r{\A[a-z][a-z0-9+.-]*://[^/]+}i, "")
  return true if tail =~ KEYED_PARAM

  tail.split(%r{[/?&=.]}).any? { |seg| seg.length >= KEY_MIN_LEN && seg.match?(OPAQUE_TOKEN) }
end
# Єдині значення, які рядок файлу секретів сміє нести. Звіряється дослівно, тож окремої граматики для аліаса,
# хвоста після посилання й голого bash-дефолту [B5] не треба: усе, чого тут немає, — знахідка.
def references(file, var)
  return [ "$#{var}", "${#{var}}" ] unless file == SECRETS_CANOPY

  [ %q[$(printf '%s' "\${TWIN:-TWIN_NOT_SET}")].gsub("TWIN", "CANOPY_#{var}") ]
end
INTERP      = /\A\$\{[^}]+\}\z/         # ${terraform.interpolation} / "${RELEASE_VERSION}"

# Measured 2026-08-29: 25 in .kamal/secrets-common + 6 in the COAP_ENV heredoc = 31; 2026-09-02
# (review): 42 with .kamal/secrets.canopy's remaps — so the floor sits ABOVE what one lost file
# leaves (31), which the old 20 did not: a total parse failure of secrets.canopy passed it.
# ⊕ Pattern broadened the same day (15 suffixes → 11): the generic `_KEY` subsumes four
# narrower ones and caught TURBO_SIGNED_STREAM_KEY, which none of them matched. Zero false
# positives on the live tree — a var named `*_KEY` on an env surface is a secret by name.
# A parse that breaks returns [] and the gate prints ✓ — so assert the set is still there.
# ⊕ [DOC-T.131 · W5] Re-measured 2026-11-30 after the Solana cut: 19 (secrets-common) + 6
# (secrets.canopy) + 7 (COAP_ENV heredoc) = 32 — the Solana RPC and keypair left both shell files.
# The largest one-file residue is 26 (secrets.canopy lost), so 31 still reddens the loss of ANY
# one file, with the same one-name slack the old 35-at-36 carried. A deliberate population change.
# ⊕ [DOC-T.131 · W2] Re-measured 2026-12-03 after the slasher cut: 18 (secrets-common) + 5
# (secrets.canopy) + 7 (COAP_ENV heredoc) = 30 — ORACLE_SLASHER_PRIVATE_KEY left both shell files.
# The largest one-file residue is 25 (secrets.canopy lost), so 29 still reddens the loss of ANY
# one file with the same one-name slack. Reproduce: count SECRET_NAME-matching non-empty pairs
# per surface with this file's own dotenv_pairs / anchor_coap_pairs. A deliberate population change.
# ⊕ [DOC-T.131 · W1] Re-measured 2026-12-04 after the mint cut: 16 (secrets-common) + 3
# (secrets.canopy) + 7 (COAP_ENV heredoc) = 26 — ORACLE_MINTER_PRIVATE_KEY and
# ALCHEMY_POLYGON_RPC_URL left both shell files. The largest one-file residue is 23 (secrets.canopy
# lost), so 25 still reddens the loss of ANY one file with the same one-name slack. Reproduce:
# `ruby scripts/deploy_secret_scan.rb` prints the total; the per-file split as above.
SUBJECT_FLOOR = 25
# F's own lantern: 5 fallback slots in the base manifest + 5 canopy overrides on 2026-09-02 = 10,
# and the floor IS that count — losing one override reddens it (it sat at 8 until review).
# ⊕ [DOC-T.131 · W5] Re-measured 2026-11-30: the Celo pair left both manifests with the Celo rail,
# so 3 base slots + 3 canopy overrides = 6 — a deliberate population change, not a collapse.
# ⊕ Same day, Solana cut: SOLANA_RPC_URL_FALLBACK_1 left both manifests → 2 + 2 = 4.
# ⊕ [DOC-T.131 · W1] Re-measured 2026-12-04: the Polygon pair left both manifests with the mint →
# 0 + 0 = 0. Invariant F has NO subject today, and the floor says so honestly rather than pretending
# to guard an empty set: F's check stays (a returning `*_RPC_URL_FALLBACK_N` is judged on arrival),
# and the day one returns, this floor goes back to its count IN THE SAME COMMIT.
FALLBACK_FLOOR = 0

# [DOC-T.131 · W5] ORACLE_CELO_PRIVATE_KEY (Celo) і SOLANA_WALLET_KEYPAIR (Solana) знято зрізом W5;
# ORACLE_SLASHER_PRIVATE_KEY — зрізом W2 (2026-12-03, бекенд-тримача SLASHER_ROLE немає);
# імʼя набору — без числа (доти SIGNING_QUINTET): склад рухається (W5 зняв двох членів, W1 і
# активація SEC.17 знімуть ще), тож його несуть члени нижче, а не лічильник в імені (docs/00_06 §1).
# ORACLE_MINTER_PRIVATE_KEY — зрізом W1 (2026-12-04, мінт знято; імʼя — у RETIRED_NAMES нижче).
SIGNING_SET = %w[
  ETHEREUM_ANCHOR_PRIVATE_KEY
].freeze

# Retired signer names as structural keys. [W2, 2026-12-03] the slasher pair and [W1, 2026-12-04] the
# minter pair: no backend signs with them, but the testnet SCC outlives the cut and the keys keep their
# roles there (the roles stand, no revocation is planned — Р3, 2026-12-20) — so on a deploy surface each is a live
# burn or mint capability, not clutter (the GitHub secrets themselves stay until the end of the
# campaign by the «П4 — W5» precedent; `audit_deploy_secret_scope` RETIRED is deliberately not widened).
RETIRED_NAMES = {
  "ORACLE_PRIVATE_KEY" => "INF.22 retired it; use the dedicated keys",
  "ORACLE_SLASHER_PRIVATE_KEY" => "W2 removed the backend slasher, and the key holds SLASHER_ROLE on the testnet SCC — the roles stand; no revocation is planned",
  "ORACLE_SLASHER_KMS_KEY_VERSION" => "W2 removed the backend slasher, and a KMS slasher key would sign for SLASHER_ROLE on the testnet SCC — the roles stand; no revocation is planned",
  "ORACLE_MINTER_PRIVATE_KEY" => "W1 removed the backend minter, and the key holds MINTER_ROLE on the testnet SCC — the roles stand; no revocation is planned",
  "ORACLE_MINTER_KMS_KEY_VERSION" => "W1 removed the backend minter, and a KMS minter key would sign for MINTER_ROLE on the testnet SCC — the roles stand; no revocation is planned"
}.freeze

failures = []
secret_subjects = 0
fallback_subjects = 0
bare_url_subjects = 0

# --- readers -----------------------------------------------------------------

# → [[scope_label, clear_hash, secret_names], ...] — кожен env маніфеста в кожній формі, яку приймає
# Kamal::Configuration::Env: {clear, secret, tags}; плоский хеш (увесь — clear); мітка з тими самими двома
# формами; секрет «ІМʼЯ:ДЖЕРЕЛО», де судимо обидві половини, бо під аліасом ключ підпису дістали б усі ролі.
def env_scopes(label, env)
  env = {} unless env.is_a?(Hash)
  clear   = (env.keys & %w[clear secret tags]).empty? ? env : env["clear"] || {}
  secrets = Array(env["secret"]).flat_map { |name| name.to_s.split(":", 2) }
  [ [ label, clear, secrets ] ] + (env["tags"] || {}).flat_map { |tag, spec| env_scopes("#{label}.tags.#{tag}", spec) }
end

def env_blocks(cfg)
  # A hash-form role may carry its own env block; the array form (bare host list) carries none.
  own = %w[servers accessories].flat_map do |kind|
    cfg[kind].is_a?(Hash) ? cfg[kind].map { |name, spec| [ "#{kind}.#{name}", spec ] } : []
  end
  env_scopes("env", cfg["env"]) + own.flat_map { |label, spec| spec.is_a?(Hash) ? env_scopes(label, spec["env"]) : [] }
end

# Форми Dotenv, яким Kamal читає обидва файли секретів: необовʼязковий `export`, пробіли довкола «=»,
# «ІМʼЯ: значення». Рядок поза цією граматикою вертається як [nil, рядок] і є знахідкою: мовчки
# пропущений, він проніс би своє значення повз інваріант A.
ASSIGNMENT = /\A\s*(?:export\s+)?([A-Z][A-Z0-9_]*)(?:\s*=|:\s)(.*)\z/

def dotenv_pairs(text)
  text.lines(chomp: true).reject { |l| l.strip.empty? || l.lstrip.start_with?("#") }.map do |l|
    m = l.match(ASSIGNMENT)
    m ? [ m[1], m[2].strip ] : [ nil, l.strip ]
  end
end

# The heredoc is located exactly as in spec/deploy/anchor_coap_env_spec.rb.
def anchor_coap_pairs
  lines  = File.read(ANCHOR_TF).lines
  start  = lines.index { |l| l.include?("<< 'COAP_ENV'") } or raise "coap.env heredoc start not found"
  length = lines[(start + 1)..].index { |l| l.strip == "COAP_ENV" } or raise "coap.env heredoc end not found"
  dotenv_pairs(lines[start + 1, length].join)
end

# --- YAML surfaces (config/deploy.yml + canopy) -------------------------------

configs = { KAMAL_BASE => YAML.safe_load_file(KAMAL_BASE), KAMAL_CANOPY => YAML.safe_load_file(KAMAL_CANOPY) }

configs.each do |file, cfg|
  # Kamal рендерить маніфест через ERB, а тут він читається сирим: `<%= ENV["…"] %>` у clear дав би ключ підпису
  # всім ролям під будь-яким іменем.
  failures << "#{file}: an ERB tag — Kamal renders it, this scan reads it raw; a secret goes through env.secret" if File.read(file).include?("<%")
  env_blocks(cfg).each do |scope, clear, secret_names|
    clear.each do |var, value|
      str = value.to_s
      # A — a secret-named var in a CLEAR block must not carry a real value.
      if var.to_s =~ SECRET_NAME && !(str == PLACEHOLDER || str =~ INTERP || str.strip.empty?)
        failures << "#{file}: #{scope}.clear.#{var} carries a non-placeholder literal '#{str[0, 12]}…' — secret vars must be #{PLACEHOLDER} / ${var}"
      end
      # D — present-but-empty.
      failures << "#{file}: #{scope}.clear.#{var} is present-but-empty — B1 silences autodetect/derive; omit the key or give it a value" if value.nil? || str.strip.empty?
# F — a keyed URL under a keyless fallback name is a committed secret A cannot see.
if var.to_s =~ FALLBACK_NAME
  fallback_subjects += 1
  failures << "#{file}: #{scope}.clear.#{var} looks KEYED ('#{str[0, 28]}…') — *_RPC_URL_FALLBACK_N carries keyless literals only; a keyed fallback goes through env.secret under a _RPC_URL-suffixed name (ARCH.114)" if str =~ KEYED_URL
end
# F2 — a shape test on ANY bare `*_URL` literal in clear [DEPLOY-1, 2026-09-06].
# 🔑 Why shape and not NAME: widening SECRET_NAME to a bare `_URL` was MEASURED first
# (the order 00_08 §5 demands) — 15 `*_URL` names on the deploy surface, 11 already
# covered, and of the 4 new hits three are out of scope (two CI-only, one already in
# env.secret). So a name rule would buy ONE real subject at 25 % precision — the same
# order as two gates already refused. The shape rule instead costs NOTHING today (no
# `*_URL` literal lives in clear since the W5 cut took the keyless `THE_GRAPH_API_URL`)
# and closes the future hole: a keyed vendor URL landing in clear under a bare `*_URL`
# name (`…/api/<32-hex key>/…`) is what `keyed_url_value?` matches.
# ⚠️ Ceiling: SHAPE only — a vendor that keys by hostname passes. The predicate is F2's own
# (`keyed_url_value?`), NOT F's KEYED_URL: see the measurement at its definition.
# ⛔ No subject FLOOR here, and that is a decision, not an omission: the prescribed fix for a
# keyed value IS to move it into env.secret, which empties this set legitimately. A floor
# would red on the correct remediation — the one shape a gate must never punish.
if var.to_s.end_with?("_URL") && var.to_s !~ FALLBACK_NAME
  bare_url_subjects += 1
  failures << "#{file}: #{scope}.clear.#{var} looks KEYED ('#{str[0, 28]}…') — a keyed URL in a PUBLIC repo is a leaked secret; move it to env.secret (DEPLOY-1)" if keyed_url_value?(str)
end
    end

    # B2 — retired name as a structural key.
    RETIRED_NAMES.each do |name, why|
      failures << "#{file}: retired #{name} in #{scope} — #{why}" if clear.key?(name) || secret_names.include?(name)
    end

    # B — signing set allow-list: only servers.job may carry it. Global env.secret is inherited by
    # EVERY role, so it is the widest leak of all and is judged here too.
    next if scope == "servers.job"

    leaked = SIGNING_SET & secret_names
    failures << "#{file}: signing set #{leaked} in #{scope} — must be servers.job ONLY (global env.secret is inherited by every role, coap included)" if leaked.any?
  end
end

# B — the completeness half, base config only (canopy's own job role is judged by B3).
job_secrets = Array(configs[KAMAL_BASE].dig("servers", "job", "env", "secret"))
missing = SIGNING_SET - job_secrets
failures << "#{KAMAL_BASE}: signing set missing from servers.job env.secret: #{missing}" if missing.any?

# B3 — canopy must not INHERIT the base job role's signing set. Two legal shapes:
#   · the ARRAY form (web-only canopy): replaces the base hash wholesale;
#   · the HASH form (canopy with its OWN job role — ⚖️ founder 2026-09-02, 00_07 OPS.37): legal
#     ONLY when `servers.job.env.secret` is declared THERE as an array EQUAL to the signing set (an
#     own array REPLACES the inherited one, and those names are exactly what
#     `.kamal/secrets.canopy` remaps from the CANOPY_* twins — B4), AND a declared `coap` role
#     carries NO hosts (deep_merge cannot delete the base coap role, and a second `5683/udp`
#     publisher on the shared host would collide with production's dormant fallback the day
#     production deploys).
canopy_servers = configs[KAMAL_CANOPY]["servers"]
if canopy_servers.is_a?(Hash)
  canopy_job = canopy_servers["job"]
  own = canopy_job.is_a?(Hash) && canopy_job.dig("env", "secret").is_a?(Array) ? canopy_job.dig("env", "secret") : nil
  if own.nil?
    failures << "#{KAMAL_CANOPY}: hash-form `servers:` without an OWN `job.env.secret` array — deep_merge is a keys-UNION, so the base job role's signing set (production-scoped secrets) is inherited silently → present-empty inject → Web3NetworkGuard raise (B3)"
  elsif own.sort != SIGNING_SET.sort
    failures << "#{KAMAL_CANOPY}: canopy job.env.secret must be EXACTLY the signing set (got #{own.inspect}) — each name is remapped from its CANOPY_* twin by secrets.canopy (B4); an extra name is a deploy surface the slot must not carry (B3)"
  end
  coap = canopy_servers["coap"]
  if !coap.is_a?(Hash) || !coap.key?("hosts")
    failures << "#{KAMAL_CANOPY}: hash-form `servers:` must neutralise `coap:` explicitly (`hosts: []`) — an omitted coap role is INHERITED from the base together with its 5683/udp publish (B3)"
  elsif Array(coap["hosts"]).any?
    failures << "#{KAMAL_CANOPY}: canopy declares a coap role WITH hosts — a second 5683/udp publisher on the shared host, colliding with production's dormant fallback; neutralise it with `hosts: []` (B3)"
  end
  # `allow_empty_roles: true` is destination-WIDE (Kamal 2.12 has no per-role form), so the same
  # flag that neutralises coap would let an emptied job role deploy web-only in silence. An
  # OMITTED `hosts:` is inherited (fine); a DECLARED-empty one is the typo this catches.
  if canopy_job.is_a?(Hash) && canopy_job.key?("hosts") && Array(canopy_job["hosts"]).empty?
    failures << "#{KAMAL_CANOPY}: canopy job role declares `hosts:` EMPTY — allow_empty_roles is destination-wide, so the job role would silently not deploy (B3)"
  end
elsif !canopy_servers.is_a?(Array)
  failures << "#{KAMAL_CANOPY}: `servers:` must be the ARRAY form or a hash with an OWN job.env.secret (B3)"
end

# --- text surfaces (.kamal/secrets-common + secrets.canopy + anchor COAP_ENV) --

[ [ SECRETS_FILE,   dotenv_pairs(File.read(SECRETS_FILE)),   :shell ],
  [ SECRETS_CANOPY, dotenv_pairs(File.read(SECRETS_CANOPY)), :shell ],
  [ ANCHOR_TF,      anchor_coap_pairs,                       :interp ] ].each do |file, pairs, form|
  pairs.each do |var, value|
    if var.nil?
      failures << "#{file}: unreadable line '#{value[0, 12]}…' — write NAME=reference; a line this scan cannot read is a line it cannot clear"
      next
    end
    # D — present-but-empty (both forms).
    if value.empty?
      failures << "#{file}: #{var}= is present-but-empty — B1 silences autodetect/derive; omit the line or give it a value"
      next
    end
    # B2 — retired name as a structural key (never a grep: the name appears in prose here).
    RETIRED_NAMES.each { |name, why| failures << "#{file}: retired #{name} declared — #{why}" if var == name }
    secret_subjects += 1 if var =~ SECRET_NAME
    # A — у файлах секретів секретом є кожен рядок, у heredoc анкера — лише названий секретом.
    if form == :shell
      allowed = references(file, var)
      failures << "#{file}: #{var} must be exactly #{allowed.join(' or ')} (got '#{value[0, 12]}…') — another name hides the secret from invariant B, anything past the reference is a committed literal" unless allowed.include?(value)
    elsif var =~ SECRET_NAME && value != PLACEHOLDER && value !~ INTERP
      failures << "#{file}: #{var} carries a non-reference literal '#{value[0, 12]}…' — must be #{PLACEHOLDER} / ${terraform interpolation}"
    end
  end
end

# Production-прогін Kamal читає ще й голий `.kamal/secrets`: файл, якого цей скан не бачить, проніс би все,
# що судиться вище.
(Dir[".kamal/secrets*"] - [ SECRETS_FILE, SECRETS_CANOPY ]).each do |file|
  failures << "#{file}: a secrets file this scan does not read — keep the line in #{SECRETS_FILE} or #{SECRETS_CANOPY}, or teach the scan the file"
end

# Lantern on our own subject set — a broken text parse returns [] and prints ✓ otherwise.
failures << "fallback subject set collapsed: #{fallback_subjects} *_RPC_URL_FALLBACK_N vars scanned across both manifests, floor is #{FALLBACK_FLOOR} — invariant F judged nothing" if fallback_subjects < FALLBACK_FLOOR
failures << "subject set collapsed: #{secret_subjects} secret-named vars scanned, floor is #{SUBJECT_FLOOR} — the parser, not the tree, is the likely change" if secret_subjects < SUBJECT_FLOOR

# B4 — canopy isolation is STRUCTURAL, not CI-only. Every shared external resource the base
# secrets-common names (production Redis; the mainnet RPCs) must be remapped here from its
# CANOPY_* twin with the loud placeholder fallback — never a silent fall-through to the base
# name, which would put staging on production Redis / a mainnet endpoint exactly on the local
# `kamal deploy -d canopy` path DEPLOY-DAY Phase 3 names. The RPC names are the guard's
# `RPC_URL_ENVS` [INF.27 move (2)]; the list is spelled out rather than read from the guard so
# this stdlib script stays Rails-free — a divergence reds `web3_env_loudness_spec`, not here.
# [OPS.37 ⚖️ 2026-09-02] + the testnet signer set behind canopy's own job role (the Devnet
# fee-payer's public trio left with the Solana rail — W5): the base names resolve to the PRODUCTION signing set (Environment-scoped,
# "" on this slot) — a missing remap here is either a refused boot or, on a local run with
# production keys in the shell, staging signing real value.
# ⊕ [W1, 2026-12-04] ALCHEMY_POLYGON_RPC_URL and ORACLE_MINTER_PRIVATE_KEY left with the mint.
CANOPY_REMAPS = %w[
  REDIS_URL ALCHEMY_ETHEREUM_RPC_URL
  ETHEREUM_ANCHOR_PRIVATE_KEY
].freeze
# The FORM of each remap is A's (`references`); what is left to judge here is that the remap exists.
(CANOPY_REMAPS - dotenv_pairs(File.read(SECRETS_CANOPY)).map(&:first)).each do |name|
  failures << "#{SECRETS_CANOPY}: no #{name} remap — canopy inherits secrets-common's $#{name} (the PRODUCTION value) on a local destination run"
end

# --- C: .dockerignore --------------------------------------------------------

# Invariant C — the two IGNORE files keep secret material out of the two places it must never
# reach: the PUBLIC GHCR image and the PUBLIC git history.
#   .dockerignore — a leaked RAILS_MASTER_KEY would decrypt a shipped credentials.yml.enc.
#   .gitignore    — `gha-creds-*.json` is the LIVE WIF credential that
#                   `google-github-actions/auth` writes INTO the workspace (measured run
#                   33499357498, where it made the checkout dirty and pre-build aborted).
# 🔴 BOTH files are judged, and that is the whole point of the pair: the docker build context
# IS the workspace, so `.gitignore` stops the COMMIT and `.dockerignore` stops the IMAGE, and
# neither implies the other (the commit that added them says exactly this). Gating only one
# leaves the other a rule with no carrier — which is what it was until 2026-09-01.
DOCKERIGNORE_MUST = [
  "config/credentials.yml.enc", "config/master.key", "config/credentials/*.key",
  # ⚠️ No leading slash in the live file, and the matcher below strips at most ONE — so this
  # entry matches `gha-creds-*.json` as written AND a future `/gha-creds-*.json`.
  "gha-creds-*.json"
].freeze
GITIGNORE_MUST = [ "gha-creds-*.json" ].freeze
{ ".dockerignore" => DOCKERIGNORE_MUST, ".gitignore" => GITIGNORE_MUST }.each do |file, must|
  unless File.exist?(file)
    failures << "#{file} is missing entirely"
    next
  end
  lines = File.read(file).lines.map(&:strip)
  must.each do |pat|
    excluded = lines.any? { |l| !l.start_with?("!") && l.sub(%r{\A/}, "") == pat }
    failures << "#{file}: no exclusion for #{pat} — " \
                "#{file == '.gitignore' ? 'a live WIF credential becomes committable' : 'would ship into the public image'}" unless excluded
  end
  negated = lines.select { |l| l.start_with?("!") && l.match?(/credential|master\.key|\.enc|gha-creds/i) }
  failures << "#{file}: a negation re-includes a secret file: #{negated}" if negated.any?
end

if failures.empty?
  puts "✓ Deploy-secret scan: #{secret_subjects} secret-named vars carry references only (#{fallback_subjects} keyless fallback slots, #{bare_url_subjects} bare *_URL literals); signing set job-only (global env.secret clean); canopy job role inherits nothing (B3); canopy overlay remaps all #{CANOPY_REMAPS.size} shared resources"
else
  puts "DEPLOY-SECRET SCAN FAILED:"
  failures.each { |f| puts "  ✗ #{f}" }
  exit 1
end
