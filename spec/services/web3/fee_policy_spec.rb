# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# 🔴 [ARCH.62] Fee-політика на КОЖНОМУ новонародженому EVM-клієнті.
#
# `eth 0.5.17` ставить fee у власному конструкторі (42.69 / 1.01 Gwei — константи, які гем сам
# позначає `# Do not use.`) і ціни з ноди не питає ніколи. За EIP-1559 занизький `maxFee` не
# економить — він робить tx НЕВКЛЮЧАБЕЛЬНИМ.
# ⊕ [DOC-T.131 · W1, 2026-12-04] Гілку Polygon (вимір fee з ноди, пара `POLYGON_*_FEE_GWEI`) знято
# разом із мінтом; приклади виміру — тег `pre-w1-cut-2026-12-04`. Лишається гілка Ethereum (якір).
RSpec.describe Web3::FeePolicy do
  let(:client) { instance_double(Eth::Client, :max_fee_per_gas= => nil, :max_priority_fee_per_gas= => nil) }

  describe ".network_for" do
    it "впізнає мережу з імені ENV-ключа" do
      expect(described_class.network_for("ALCHEMY_ETHEREUM_RPC_URL")).to eq(:ethereum)
    end

    # Ключ, з якого мережа НЕ впізнається, політики не дістане — Polygon серед них з W1.
    it "віддає nil на ключ без імені мережі (і на Polygon після W1)" do
      aggregate_failures do
        expect(described_class.network_for("SOME_OTHER_RPC_URL")).to be_nil
        expect(described_class.network_for("ALCHEMY_POLYGON_RPC_URL")).to be_nil
      end
    end
  end

  describe ".apply!" do
    it "ставить ратифіковані L1-числа для Ethereum (поведінка якоря незмінна)" do
      described_class.apply!(client, "ALCHEMY_ETHEREUM_RPC_URL")

      aggregate_failures do
        expect(client).to have_received(:max_fee_per_gas=).with(100 * (10**9))
        expect(client).to have_received(:max_priority_fee_per_gas=).with(2 * (10**9))
      end
    end

    it "ENV-пін оператора бʼє дефолт" do
      allow(ENV).to receive(:fetch).and_call_original
      allow(ENV).to receive(:fetch).with("ETHEREUM_MAX_FEE_GWEI", 100).and_return("500")
      allow(ENV).to receive(:fetch).with("ETHEREUM_PRIORITY_FEE_GWEI", 2).and_return("40")

      described_class.apply!(client, "ALCHEMY_ETHEREUM_RPC_URL")

      aggregate_failures do
        expect(client).to have_received(:max_fee_per_gas=).with(500 * (10**9))
        expect(client).to have_received(:max_priority_fee_per_gas=).with(40 * (10**9))
      end
    end

    it "не чіпає клієнта мережі без політики (no-op, не вигадане число)" do
      described_class.apply!(client, "SOME_OTHER_RPC_URL")

      expect(client).not_to have_received(:max_fee_per_gas=)
    end
  end
end
