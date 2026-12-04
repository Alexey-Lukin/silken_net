# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# ⊕ [DOC-T.131 · W1] Макро моделі (і три носії — `Organization`, `Wallet`, `BlockchainTransaction`)
# знято разом із мінтом; лишається дім правила, який читає boot-guard (`Security::Web3NetworkGuard`).
RSpec.describe EthAddressValidatable do
  describe "ETH_ADDRESS_FORMAT (shape layer)" do
    it "accepts 0x + 40 hex and refuses anything else" do
      format = described_class::ETH_ADDRESS_FORMAT
      aggregate_failures do
        expect(format.match?("0xAb5801a7D398351b8bE11C439e05C5B3259aeC9B")).to be(true)
        expect(format.match?("Ab5801a7D398351b8bE11C439e05C5B3259aeC9B")).to be(false)
        expect(format.match?("0x#{'a' * 39}")).to be(false)
        expect(format.match?("REQUIRED_SECRET_NOT_SET")).to be(false)
      end
    end
  end

  # [ARCH.56] EIP-55: shape alone cannot see a typo — 40 hex stay 40 hex. A mixed-case
  # address carries its own checksum, so a mismatch is a mistyped character.
  describe ".eip55_valid?" do
    # Same address with ONE final character flipped (…aeC9B → …aeC9A) — the exact
    # single-char typo class the checksum exists to catch.
    let(:mistyped) { "0xAb5801a7D398351b8bE11C439e05C5B3259aeC9A" }

    it "is false for a mistyped mixed-case address and true for every accepted form" do
      aggregate_failures do
        expect(described_class.eip55_valid?(mistyped)).to be(false)
        expect(described_class.eip55_valid?("0xAb5801a7D398351b8bE11C439e05C5B3259aeC9B")).to be(true)
        expect(described_class.eip55_valid?(mistyped.downcase)).to be(true)
        expect(described_class.eip55_valid?("0x#{mistyped.delete_prefix('0x').upcase}")).to be(true)
      end
    end
  end
end
