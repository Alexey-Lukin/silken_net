# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# Pure content-judge for unsafe Web3 wiring. Mirrors
# `Security::WeakKeyDetector`: `.violations(env)` returns an array of
# human-readable strings (empty = safe); the companion initializer
# (`config/initializers/web3_network_guard.rb`) decides WHEN to enforce
# (production / WEB3_STRICT_MODE) and raises `SecurityError`.
#
# ⊕ [DOC-T.131 · W1, 2026-12-04] What is left to judge is the weekly L1 anchor: the Polygon
#   mint half of this guard (the Polygon RPC and its keyless fallbacks, the boot-critical
#   minter key and its Cloud-KMS twin, the DAO-treasury and SCC addresses, the silent-RPC
#   presence rule they fed) left with the mint (01_03 §4 ⊕ «П4 — W1»). With it went the
#   one demand «a signer process must hold a key»: an ABSENT anchor key passes here (its own
#   worker reads it lazily), a present one is format-checked. ⚠️ On the Kamal surface «absent»
#   does not exist — a name from `env.secret` arrives at least as "", and "" is refused below —
#   so for a deploy the key is boot-critical and `verify-secrets` gates it (06_04 §1.4).
#
# Chain identity. The realistic misconfiguration — an `*_RPC_URL` left on the wrong
#   chain family — is caught by a host/marker scan, since there is NO chain-id constant
#   in the code. A live `eth_chainId` probe is deliberately NOT done at boot: it would
#   make booting depend on RPC liveness (an availability failure worse than the config
#   bug it guards). A runtime chain-id assertion can layer on later.
#   ⊕ Which direction is "wrong" is declared per slot by `CHAIN_ENV_VAR` (see below) —
#   on mainnet a testnet endpoint anchors on a throwaway chain; on a testnet slot a
#   mainnet endpoint lets staging sign real transactions. Both refuse to boot.
#
# Oracle signer keys. Every present oracle-family key is format-checked. The retired
#   names are a tripwire: a value under any of them is a plaintext surface no code reads —
#   and for the minter and slasher names a key that may still hold a role on the testnet
#   SCC, where the roles stand (no revocation is planned — ⚖️ 2026-12-20, «П4 — договір NaaS» Р3) —
#   so refuse it and zombie
#   deploy-config can't linger.
#
# Silent-address ENVs. Not secrets — public addresses whose FAILURE MODE is the problem:
#   a read-site that never raises, so a missing / placeholder / garbage value never
#   surfaces as a config bug. Boot is the only loud moment this class has. Values are
#   never echoed into the violation text — a mispasted secret must not leak into logs.
#   🔴 "Boot is the only loud moment" is a claim about EVERY container that reads the
#   var, which is why the verdict — presence AND format alike — is scoped per-VARIABLE
#   (`web:` in the map below) and not by `signer_process:` alone: three process classes
#   (job · web · coap), and a class that never reads a var judges neither its presence
#   nor its value [INF.27 Q3]. ⚠️ The tempting one-line fix — drop the scoping entirely —
#   breaks a neighbour: `coap_listener` loads every initializer and its
#   `/etc/silkennet/coap.env` carries no contract address (an OBSERVATION about the seed
#   heredoc in `terraform/compute.tf`, not a canonized invariant; `spec/deploy/anchor_coap_env_spec.rb`
#   judges the heredoc, never the live file). ⛔ Adding an address var? The map makes you
#   answer `web:` — grep the var and see whether ANY process of that class reads it (a
#   controller, or a rake task that runs inside the web container). ⚖️ [INF.27 Q2/Q3,
#   2026-09-01] The criterion is "read by the class", not "controller-reachable".
module Security
  module Web3NetworkGuard
    module_function

    # EVM RPC vars whose URL must sit on the chain family the slot declares.
    RPC_URL_ENVS = %w[
      ALCHEMY_ETHEREUM_RPC_URL
    ].freeze

    # Testnet host/path markers, alnum-boundary-anchored so a mainnet URL can't
    # match by coincidence (a random API-key token never trips it).
    TESTNET_MARKER =
      /(?<![a-z0-9])(?:amoy|mumbai|sepolia|hoodi|goerli|holesky|ropsten|rinkeby|kovan|testnet|devnet)(?![a-z0-9])/i

    # Declared chain family of this deploy slot [OPS.37 — the `production` split].
    # `production` used to carry TWO claims at once — "hardened runtime" and "this is real
    # money" — and a staging slot needs the FIRST WITHOUT THE SECOND. The runtime half stays
    # where it was (`Rails.env.production?` ∨ `WEB3_STRICT_MODE`, both read by the companion
    # initializer, which is why patching only one of them would not work); the chain half
    # lives HERE, as a second axis beside `signer_process:`.
    #
    # ⛔ This is NOT a bypass, and the distinction is the whole design. Each value is an
    # ASSERTION the wiring must satisfy, and the two are mirror images: `mainnet` refuses a
    # testnet endpoint, `testnet` refuses a mainnet one (a staging slot able to sign real
    # transactions). So a mis-DECLARED slot fails exactly as loudly as a mis-WIRED one, and
    # an absent declaration lands on `mainnet`, i.e. the strict side: a forgotten flag can
    # never downgrade safety, only refuse a boot.
    CHAIN_ENV_VAR = "WEB3_CHAIN_ENV"
    CHAIN_ENVS = %w[mainnet testnet].freeze
    DEFAULT_CHAIN_ENV = "mainnet"

    # secp256k1 private key: 32 bytes hex, optional 0x prefix.
    HEX64 = /\A(?:0x)?[0-9a-fA-F]{64}\z/

    # Every dedicated secp256k1 signer key (format-checked when present).
    ORACLE_KEY_ENVS = %w[
      ETHEREUM_ANCHOR_PRIVATE_KEY
    ].freeze

    # Retired signer names — no code reads them; presence = config that must not exist.
    # [INF.22] the shared fallback. [W2 · W1, DOC-T.131] the backend slasher and minter: no code
    # signs with them, but the testnet SCC outlives the cut, so the key keeps its role there (the
    # roles stand, no revocation is planned — Р3) — a value under any of these names is a live
    # burn or mint capability in a container's environ.
    RETIRED_KEY_ENVS = {
      "ORACLE_PRIVATE_KEY" => "RETIRED (INF.22) — no code reads it",
      "ORACLE_SLASHER_PRIVATE_KEY" => "RETIRED (W2) — no backend slasher, yet the key holds SLASHER_ROLE on the testnet SCC — the roles stand; no revocation is planned",
      "ORACLE_SLASHER_KMS_KEY_VERSION" => "RETIRED (W2) — no backend slasher, yet a KMS slasher key would sign for SLASHER_ROLE on the testnet SCC — the roles stand; no revocation is planned",
      "ORACLE_MINTER_PRIVATE_KEY" => "RETIRED (W1) — W1 removed the backend minter, and the key holds MINTER_ROLE on the testnet SCC — the roles stand; no revocation is planned",
      "ORACLE_MINTER_KMS_KEY_VERSION" => "RETIRED (W1) — W1 removed the backend minter, and a KMS minter key would sign for MINTER_ROLE on the testnet SCC — the roles stand; no revocation is planned"
    }.freeze

    # ETH-address ENVs whose read-sites fail SILENT → boot is their only loud gate.
    # ENV → `cost:` what the silence costs (goes into the violation text) +
    #       `web:`  is there a read-site in the WEB class, i.e. must the WEB container
    #               demand presence too (see the header note).
    #   · ANCHOR  2 sites, ONE web-reachable — Mrv::LineageReportService via lib/tasks/mrv.rake
    #             (a rake in the web container writes ENV[] straight into the MRV-lineage
    #             bundle's `anchor_contract`; the weekly StateAnchorService read is LOUD).
    SILENT_ADDRESS_ENVS = {
      "ETHEREUM_ANCHOR_CONTRACT" => { web: true,
                                      cost: "the MRV-lineage bundle (ISO 14064/Verra evidence surface) " \
                                            "carries a null or FALSE anchor_contract silently — " \
                                            "Mrv::LineageReportService reads ENV[] with no default; " \
                                            "the weekly anchor worker is loud, this read-site is not" }
    }.freeze

    # `env` defaults to ENV but is injectable for tests.
    # `signer_process:` / `web_process:` name the process class (job · web · coap): the
    # address verdict is asked wherever the var is READ, and a class that reads nothing
    # judges nothing. Both default to the STRICT side for the same reason `chain_env`
    # defaults to `mainnet` — a caller that forgets an axis can only over-refuse a boot,
    # never under-protect one. Key FORMAT checks run everywhere a key IS present.
    def violations(env = ENV, signer_process: true, web_process: true)
      chain_violations(env) +
        oracle_violations(env) +
        address_violations(env, signer_process: signer_process, web_process: web_process)
    end

    # The declared chain family, normalised. Absent → the fail-closed default.
    def chain_env(env = ENV)
      env[CHAIN_ENV_VAR].presence&.strip&.downcase || DEFAULT_CHAIN_ENV
    end

    def chain_violations(env)
      declared = chain_env(env)
      unless CHAIN_ENVS.include?(declared)
        # Never silently fall back to the strict value: a typo would then produce a slot
        # that is strict for the wrong reason, and the operator would have no way to see it.
        return [ "[chain] #{CHAIN_ENV_VAR} is #{declared.inspect}, which is not one of " \
                 "#{CHAIN_ENVS.join('/')} — refusing to guess which chain family this slot " \
                 "targets. Leave it unset for #{DEFAULT_CHAIN_ENV}." ]
      end

      testnet = declared == "testnet"

      RPC_URL_ENVS.filter_map do |var|
        url = env[var]
        next if url.blank?

        marker = url[TESTNET_MARKER]

        if testnet
          next if marker

          "[chain] #{var} points at a MAINNET endpoint while #{CHAIN_ENV_VAR}=testnet — a " \
            "staging slot must not be able to sign real transactions. Point it at a testnet " \
            "endpoint, or drop the #{CHAIN_ENV_VAR} declaration if this slot IS mainnet."
        else
          next unless marker

          "[chain] #{var} points at a TESTNET (matched #{marker.inspect}) — an anchor on a " \
            "testnet proves nothing to a mainnet auditor. Point it at a mainnet endpoint."
        end
      end
    end

    # A blank RPC var is skipped above: an absent URL raises `KeyError` at use — no read-site
    # carries a hardcoded fallback (Celo's removed 2026-08-31, Polygon's 2026-09-03, ARCH.118).
    # ⛔ Adding a fallback back? Ask first whether the path signs: there, "works without config"
    # is the hazard, not the convenience.

    def oracle_violations(env)
      out = ORACLE_KEY_ENVS.filter_map do |var|
        key = env[var]
        # An empty / whitespace value is NOT skipped: `ENV.fetch` returns "" when the KEY
        # exists-but-blank (a known Kamal empty-inject) → `Eth::Key` raises at signing.
        # `nil` = genuinely absent → fine here (the anchor key is read lazily by its own path);
        # no Kamal container is ever in that state — see the header.
        next if key.nil? || key.match?(HEX64)

        "[oracle-key] #{var} is set but is not a 32-byte hex secp256k1 key " \
          "(expected 64 hex chars, optional 0x) — Eth::Key would raise at signing time."
      end

      # Retired-name tripwire: any value (even a valid key, even "") under a retired name is
      # config that no code reads — a pure plaintext liability on an untrusted provider.
      RETIRED_KEY_ENVS.each do |name, why|
        next if env[name].nil?

        out << "[oracle-key] #{name} is #{why}; " \
               "remove it from the deploy env (dedicated keys: #{ORACLE_KEY_ENVS.join(', ')})."
      end

      out
    end

    # The silent-address read-sites swallow config errors, so unset/garbage is only ever loud
    # HERE. The verdict is asked wherever the var is actually READ — the job process always,
    # plus the web container for the `web: true` members — and it is ONE verdict at two
    # moments: presence when the value is blank, format when it is not. The value itself is
    # never included in the message.
    def address_violations(env, signer_process: true, web_process: true)
      SILENT_ADDRESS_ENVS.filter_map do |var, spec|
        next unless signer_process || (web_process && spec.fetch(:web))

        cost  = spec.fetch(:cost)
        value = env[var]
        if value.blank?
          "[address] #{var} is not set — this would NOT crash: #{cost}."
        elsif !value.match?(EthAddressValidatable::ETH_ADDRESS_FORMAT)
          # The message must separate the two operator actions this one predicate covers:
          # a mispaste is fixed in the vault, an unfilled placeholder is fixed by deploying
          # the contract FIRST. Naming the deploy-order (rather than the placeholder literal)
          # keeps the convention's single home in the manifests, not here.
          "[address] #{var} is set but is not a 0x-prefixed 40-hex address (value not " \
            "echoed — it could be a mispasted secret, or still the deploy placeholder: " \
            "these are filled after `forge deploy` ON THE CHAIN THIS SLOT DECLARES via " \
            "#{CHAIN_ENV_VAR}, canon 06_04 §2.1) — #{cost}."
        elsif !EthAddressValidatable.eip55_valid?(value)
          # [ARCH.56] Well-formed but self-inconsistent: a mixed-case address CARRIES its
          # own EIP-55 checksum, so a mismatch is a mistyped/mispasted character, never a
          # style choice. Shape alone cannot see it — 40 hex stay 40 hex.
          "[address] #{var} is a well-formed address whose EIP-55 checksum does not match, " \
            "i.e. a mistyped or truncated-and-repadded value (value not echoed) — #{cost}."
        end
      end
    end
  end
end
