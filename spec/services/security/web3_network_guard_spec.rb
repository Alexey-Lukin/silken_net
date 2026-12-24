# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# ⊕ [DOC-T.131 · W1, 2026-12-04] Після зрізу мінту гард судить якір: RPC Ethereum на осі
# ланцюга, формат ключа якоря, RETIRED-імена (спільний фолбек, слешер, мінтер) і адресу
# контракту якоря на трьох класах процесу. Приклади Polygon RPC і його фолбеків, ключа
# мінтера та його KMS-двійника, адрес DAO-казначейства й SCC і правила silent-RPC знято
# разом із предметом (тіла — тег `pre-w1-cut-2026-12-04`).
RSpec.describe Security::Web3NetworkGuard do
  describe ".violations" do
    let(:mainnet_rpcs) { { "ALCHEMY_ETHEREUM_RPC_URL" => "https://eth-mainnet.g.alchemy.com/v2/key" } }
    let(:anchor_address) { "0x#{'d' * 40}" }
    let(:clean_env) { mainnet_rpcs.merge("ETHEREUM_ANCHOR_CONTRACT" => anchor_address) }

    it "passes a clean mainnet env" do
      expect(described_class.violations(clean_env)).to be_empty
    end

    # --- chain identity ---------------------------------------------------

    # Обидва живі публічні тестнети Ethereum — з обох боків осі: без маркера той самий URL проходить на
    # mainnet-слоті мовчки, а на testnet-слоті бут падає зі словом MAINNET.
    %w[sepolia hoodi].each do |network|
      it "knows #{network} for a testnet on either slot" do
        env = clean_env.merge("ALCHEMY_ETHEREUM_RPC_URL" => "https://eth-#{network}.g.alchemy.com/v2/key")

        expect(described_class.violations(env)).to include(a_string_matching(/\[chain\].*TESTNET/))
        expect(described_class.violations(env.merge("WEB3_CHAIN_ENV" => "testnet"))).to be_empty
      end
    end

    it "does not false-positive when a marker is glued inside an API-key token" do
      # 'sepolia' here is bounded by alnum (…9sepoliaz…) → the lookaround must not match.
      env = clean_env.merge("ALCHEMY_ETHEREUM_RPC_URL" => "https://eth-mainnet.g.alchemy.com/v2/x9sepoliaz2abc")
      expect(described_class.violations(env)).to be_empty
    end

    # --- declared chain family [OPS.37 — the `production` split] ----------
    #
    # The axis is an ASSERTION, never a bypass: both directions refuse to boot, so a
    # mis-declared slot is as loud as a mis-wired one. These examples pin BOTH edges.
    context "when the slot declares a chain family (WEB3_CHAIN_ENV)" do
      let(:testnet_rpcs) { { "ALCHEMY_ETHEREUM_RPC_URL" => "https://eth-sepolia.g.alchemy.com/v2/key" } }

      it "passes a testnet slot wired to testnet endpoints" do
        env = clean_env.merge(testnet_rpcs).merge("WEB3_CHAIN_ENV" => "testnet")
        expect(described_class.violations(env)).to be_empty
      end

      it "passes a mainnet slot that declares itself explicitly" do
        expect(described_class.violations(clean_env.merge("WEB3_CHAIN_ENV" => "mainnet"))).to be_empty
      end

      it "flags a MAINNET endpoint on a slot declared testnet (staging must not sign real value)" do
        env = clean_env.merge("WEB3_CHAIN_ENV" => "testnet")
        expect(described_class.violations(env))
          .to include(a_string_matching(/\[chain\].*ALCHEMY_ETHEREUM_RPC_URL.*MAINNET endpoint/))
      end

      # The blank-skip is load-bearing only on a TESTNET slot: there a blank judged as an
      # endpoint would read as MAINNET. Dropping `next if url.blank?` reddens this example.
      it "skips a blank RPC on a testnet slot (absence raises at use, not here)" do
        env = clean_env.merge("WEB3_CHAIN_ENV" => "testnet", "ALCHEMY_ETHEREUM_RPC_URL" => "")
        expect(described_class.violations(env).grep(/\[chain\]/)).to be_empty
      end

      it "still flags a testnet endpoint when no chain family is declared (fail-closed default)" do
        env = clean_env.merge(testnet_rpcs)
        expect(described_class.violations(env)).to include(a_string_matching(/\[chain\].*TESTNET/))
      end

      it "normalises case and surrounding whitespace" do
        env = clean_env.merge(testnet_rpcs).merge("WEB3_CHAIN_ENV" => "  TestNet ")
        expect(described_class.violations(env)).to be_empty
      end

      # An unrecognised value must never resolve to the strict default in silence.
      it "refuses an unrecognised value instead of guessing" do
        env = clean_env.merge("WEB3_CHAIN_ENV" => "staging")
        expect(described_class.violations(env))
          .to include(a_string_matching(/\[chain\].*WEB3_CHAIN_ENV is "staging".*not one of/))
      end

      # The axis must not soften the OTHER axes: an unfilled anchor address is still the
      # silent-failure class boot exists to catch.
      it "still flags a malformed anchor address on a testnet slot" do
        env = clean_env.merge(testnet_rpcs).merge("WEB3_CHAIN_ENV" => "testnet",
                                                  "ETHEREUM_ANCHOR_CONTRACT" => "REQUIRED_SECRET_NOT_SET")
        expect(described_class.violations(env)).to include(a_string_matching(/\[address\].*40-hex/))
      end
    end

    # --- oracle signer keys: format + retired names ------------------------

    # ⊕ [W1] The guard demands no signer key at boot any more: the one role that did (the
    # minter) left with the mint, and the anchor key is read lazily by its worker. That is about a
    # key which is ABSENT; a Kamal container only ever has it empty, and empty is refused (below).
    it "boots a signer process with no anchor key in its env at all" do
      expect(described_class.violations(clean_env, signer_process: true, web_process: false)).to be_empty
    end

    it "flags a retired ORACLE_PRIVATE_KEY even when it holds a valid key [INF.22]" do
      env = clean_env.merge("ORACLE_PRIVATE_KEY" => "a" * 64)
      expect(described_class.violations(env)).to include(a_string_matching(/\[oracle-key\].*RETIRED/))
    end

    it "flags a retired slasher key — the key holds SLASHER_ROLE on the testnet SCC, where the roles stand" do
      %w[ORACLE_SLASHER_PRIVATE_KEY ORACLE_SLASHER_KMS_KEY_VERSION].each do |name|
        env = clean_env.merge(name => "a" * 64)
        expect(described_class.violations(env))
          .to include(a_string_matching(/\[oracle-key\] #{name} is RETIRED \(W2\).*the roles stand; no revocation is planned/))
      end
    end

    it "flags a retired minter key — W1 removed the backend minter, the key holds MINTER_ROLE where the roles stand" do
      %w[ORACLE_MINTER_PRIVATE_KEY ORACLE_MINTER_KMS_KEY_VERSION].each do |name|
        env = clean_env.merge(name => "b" * 64)
        expect(described_class.violations(env))
          .to include(a_string_matching(/\[oracle-key\] #{name} is RETIRED \(W1\).*MINTER_ROLE.*the roles stand; no revocation is planned/))
      end
    end

    it "flags a retired ORACLE_PRIVATE_KEY that is present-but-empty" do
      env = clean_env.merge("ORACLE_PRIVATE_KEY" => "")
      expect(described_class.violations(env)).to include(a_string_matching(/\[oracle-key\].*RETIRED/))
    end

    it "flags a malformed anchor key (present but not hex)" do
      env = clean_env.merge("ETHEREUM_ANCHOR_PRIVATE_KEY" => "not-a-hex-key")
      expect(described_class.violations(env)).to include(a_string_matching(/\[oracle-key\].*hex/))
    end

    it "accepts a 0x-prefixed anchor key" do
      env = clean_env.merge("ETHEREUM_ANCHOR_PRIVATE_KEY" => "0x#{'b' * 64}")
      expect(described_class.violations(env)).to be_empty
    end

    it "flags an empty-string anchor key (Kamal empty-inject would raise at signing)" do
      env = clean_env.merge("ETHEREUM_ANCHOR_PRIVATE_KEY" => "")
      expect(described_class.violations(env))
        .to include(a_string_matching(/\[oracle-key\].*ETHEREUM_ANCHOR_PRIVATE_KEY.*hex/))
    end

    # --- silent-address set: presence + format ------------------------------

    it "flags a missing anchor address" do
      env = clean_env.except("ETHEREUM_ANCHOR_CONTRACT")
      expect(described_class.violations(env))
        .to include(a_string_matching(/\[address\].*ETHEREUM_ANCHOR_CONTRACT.*not set/))
    end

    it "flags the Kamal deploy placeholder (present-but-garbage, the likeliest real misconfig)" do
      env = clean_env.merge("ETHEREUM_ANCHOR_CONTRACT" => "REQUIRED_SECRET_NOT_SET")
      expect(described_class.violations(env)).to include(a_string_matching(/\[address\].*40-hex/))
    end

    # [ARCH.56] The shape check cannot see this one: 40 hex stay 40 hex after a typo.
    it "flags a well-formed address whose EIP-55 checksum does not match (mistyped char)" do
      env = clean_env.merge("ETHEREUM_ANCHOR_CONTRACT" => "0xAb5801a7D398351b8bE11C439e05C5B3259aeC9A")
      expect(described_class.violations(env))
        .to include(a_string_matching(/\[address\].*ETHEREUM_ANCHOR_CONTRACT.*EIP-55/))
    end

    it "accepts an all-lowercase address (unchecksummed by design, not a misconfig)" do
      env = clean_env.merge("ETHEREUM_ANCHOR_CONTRACT" => "0xab5801a7d398351b8be11c439e05c5b3259aec9b")
      expect(described_class.violations(env)).to be_empty
    end

    it "never echoes the malformed value into the violation (could be a mispasted secret)" do
      env = clean_env.merge("ETHEREUM_ANCHOR_CONTRACT" => "deadbeef-mispasted-value")
      expect(described_class.violations(env).join).not_to include("deadbeef")
    end

    # --- process scoping: THREE classes (job · web · coap) ------------------

    context "when the process is coap (neither signs nor serves)" do
      let(:kwargs) { { signer_process: false, web_process: false } }

      it "demands NO address — coap.env carries none (observation, not a gated invariant)" do
        expect(described_class.violations(mainnet_rpcs, **kwargs)).to be_empty
      end

      # [INF.27 Q3 ⚖️ 2026-09-01] Format is scoped like presence: a class that reads no
      # address judges none — the Kamal `coap` role inherits the base env.clear placeholders.
      it "ignores a malformed address that IS present — coap reads none, so it judges none" do
        env = mainnet_rpcs.merge("ETHEREUM_ANCHOR_CONTRACT" => "REQUIRED_SECRET_NOT_SET")
        expect(described_class.violations(env, **kwargs)).not_to include(a_string_matching(/\[address\]/))
      end

      it "still flags a malformed key that IS present" do
        env = mainnet_rpcs.merge("ETHEREUM_ANCHOR_PRIVATE_KEY" => "not-a-hex-key")
        expect(described_class.violations(env, **kwargs)).to include(a_string_matching(/\[oracle-key\].*hex/))
      end

      it "still flags a testnet RPC" do
        env = mainnet_rpcs.merge("ALCHEMY_ETHEREUM_RPC_URL" => "https://eth-sepolia.g.alchemy.com/v2/key")
        expect(described_class.violations(env, **kwargs)).to include(a_string_matching(/\[chain\].*TESTNET/))
      end
    end

    context "when the process is web (serves requests, holds no signer key)" do
      let(:kwargs) { { signer_process: false, web_process: true } }

      # [INF.27] The web class reads the anchor address: Mrv::LineageReportService via a rake
      # in the web container writes it into the lineage bundle's `anchor_contract`.
      it "demands the anchor address — its read-site is an MRV rake inside the web container" do
        expect(described_class.violations(mainnet_rpcs, **kwargs))
          .to include(a_string_matching(/\[address\].*ETHEREUM_ANCHOR_CONTRACT.*not set/))
      end

      it "is clean once the anchor address is present — the demand is narrow" do
        expect(described_class.violations(clean_env, **kwargs)).to be_empty
      end
    end

    context "when the process is job (signs, serves nothing)" do
      let(:kwargs) { { signer_process: true, web_process: false } }

      it "demands the anchor address — the weekly anchor worker reads it" do
        expect(described_class.violations(mainnet_rpcs, **kwargs))
          .to include(a_string_matching(/\[address\].*ETHEREUM_ANCHOR_CONTRACT.*not set/))
      end

      it "judges the FORMAT of the address too — a placeholder refuses the job" do
        env = mainnet_rpcs.merge("ETHEREUM_ANCHOR_CONTRACT" => "REQUIRED_SECRET_NOT_SET")
        expect(described_class.violations(env, **kwargs))
          .to include(a_string_matching(/\[address\].*ETHEREUM_ANCHOR_CONTRACT.*40-hex/))
      end
    end

    # Both axes default to the STRICT side, mirroring `chain_env`'s `mainnet` default.
    it "defaults web_process to the strict side" do
      expect(described_class.violations(mainnet_rpcs, signer_process: false))
        .to include(a_string_matching(/\[address\].*ETHEREUM_ANCHOR_CONTRACT.*not set/))
    end
  end
end
