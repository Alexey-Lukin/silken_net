# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# ⊕ [DOC-T.131 · W1] The distributed lock this file used to add (`Kredis.lock`, SET NX EX
# with a UUID ownership token) had ONE caller — the minter's nonce serialisation
# (`lock:web3:oracle:<address>`) — and left with it. The weekly anchor serialises its RUNS
# on a Postgres session advisory lock (`Ethereum::StateAnchorService::RUN_LOCK_KEY`) and
# resumes a crashed run on its persisted nonce slot (ARCH.66). Body — tag `pre-w1-cut-2026-12-04`.

# 🔴 KEY NAMESPACE — load-bearing on TWO axes, neither of them cosmetic.
#
# Upstash (our managed Redis) exposes exactly ONE logical database: `SELECT 1`
# answers `ERR Only 0th database is supported!` (measured against our own
# instance 2026-08-30, not read off a doc). So the numbered-DB isolation this
# stack used to assume — Sidekiq/0, Kredis/1, Rack::Attack/2 — cannot exist in
# production, and every consumer now shares one keyspace. A prefix is what keeps
# them apart. Every production Kredis key already routes through
# `Kredis.namespaced_key` (the QATT and M2M nonces), so setting
# this is sufficient — nothing needs a call-site change.
#
# 🔴 The second axis is the one that bites silently: `Kredis.clear_all` branches
# on this value. With no namespace the gem calls `FLUSHDB`; with one it deletes
# only `<namespace>:*`. On a shared keyspace an unnamespaced `clear_all` would
# wipe the Sidekiq queues and the Rack::Attack counters along with our nonces.
# ⛔ Do not "simplify" this away because the keys look readable without it.
#
# Sidekiq deliberately gets NO namespace: it cannot have one (Sidekiq 7+ raises
# ArgumentError on `namespace:`), and it does not need one — its keys (`queue:`,
# `retry`, `dead`, `stat:`, `processes`) collide with nothing here.
#
# ⚠️ NO KEY MIGRATION WAS RUN, and the argument for why that is safe belongs
# here rather than in a commit message, because it is the thing a reader will
# doubt: adding a prefix ORPHANS every pre-existing unprefixed Kredis key, and
# some of those have no TTL (`solana_pending_payouts:*`) or a 30-day one
# (`qatt_nonce:*`). It is safe in PRODUCTION for exactly one reason — the old
# config derived `/1`, which Upstash rejects, so no production Kredis key ever
# existed to orphan. It is NOT automatically safe on a self-hosted Redis (a local
# stand, or any deploy that predates this change): there the old keys survive,
# invisible. If that ever applies, `Kredis::Migration` exists in the gem; the
# blast radius to check first is the QATT replay nonces (the pending-payout counters left
# with the Solana rail — W5 — and the mint circuit-breaker flag with the mint — W1; any that
# survive on an old self-hosted Redis are inert, nothing reads them).
Kredis.global_namespace = "silken"
