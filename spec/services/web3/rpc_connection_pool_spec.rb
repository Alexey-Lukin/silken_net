# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# ⊕ [DOC-T.131 · W1, 2026-12-04] Каскад фолбеків (`NETWORK_FALLBACK_ENV_KEYS`, `fallback_env_keys:`,
# `Web3::ResilientClient`, ARCH.114) жив лише для Polygon і знятий разом із ним; приклади каскаду —
# тег `pre-w1-cut-2026-12-04`. Лишається per-thread кеш, `reset!` і освіження fee (ARCH.62).
RSpec.describe Web3::RpcConnectionPool do
  before do
    described_class.reset!
    allow(ENV).to receive(:fetch).and_call_original
  end

  after { described_class.reset! }

  # Клієнти, повернуті моками, мусять приймати fee-сеттери: політика ARCH.62
  # накладається на КОЖНОГО новонародженого клієнта пулу.
  def stub_eth_client
    instance_double(Eth::Client, :max_fee_per_gas= => nil, :max_priority_fee_per_gas= => nil)
  end

  describe ".client_for" do
    it "returns an Eth::Client instance" do
      allow(ENV).to receive(:fetch).with("ALCHEMY_ETHEREUM_RPC_URL").and_return("https://eth-rpc.example.com")
      allow(Eth::Client).to receive(:create).and_return(stub_eth_client)

      expect(described_class.client_for("ALCHEMY_ETHEREUM_RPC_URL")).to be_present
      expect(Eth::Client).to have_received(:create).with("https://eth-rpc.example.com")
    end

    it "caches the client per thread (same object returned)" do
      allow(ENV).to receive(:fetch).with("ALCHEMY_ETHEREUM_RPC_URL").and_return("https://eth-rpc.example.com")
      allow(Eth::Client).to receive(:create).and_return(stub_eth_client)

      client1 = described_class.client_for("ALCHEMY_ETHEREUM_RPC_URL")
      client2 = described_class.client_for("ALCHEMY_ETHEREUM_RPC_URL")

      expect(client1).to equal(client2)
      expect(Eth::Client).to have_received(:create).once
    end

    it "creates separate clients for different RPC URL keys" do
      allow(ENV).to receive(:fetch).with("ALCHEMY_ETHEREUM_RPC_URL").and_return("https://eth-rpc.example.com")
      allow(ENV).to receive(:fetch).with("OTHER_ETHEREUM_RPC_URL").and_return("https://other.example.com")
      allow(Eth::Client).to receive(:create).and_return(stub_eth_client, stub_eth_client)

      first = described_class.client_for("ALCHEMY_ETHEREUM_RPC_URL")
      second = described_class.client_for("OTHER_ETHEREUM_RPC_URL")

      expect(first).not_to equal(second)
    end

    it "raises KeyError when the ENV variable is not set" do
      allow(ENV).to receive(:fetch).with("TOTALLY_MISSING_URL").and_raise(KeyError)

      expect { described_class.client_for("TOTALLY_MISSING_URL") }.to raise_error(KeyError)
    end

    # ⊕ [W1] The fallback cascade is gone: a call-site kwarg must fail loudly, never silently
    # half-work (the reason the cascade lived in a NETWORK registry, ARCH.114).
    it "accepts no fallback kwargs any more" do
      expect { described_class.client_for("ALCHEMY_ETHEREUM_RPC_URL", fallback_env_keys: [ "X" ]) }
        .to raise_error(ArgumentError)
    end
  end

  # 🔴 [INF.22] Транспорт на СПРАВЖНЬОМУ клієнті, не на дублі: гем (eth 0.5.18) кличе `#body`
  # на `HTTPX::ErrorResponse` і ховає обрив у `NoMethodError` — форму, якої жоден дубль
  # не породжує, тож спека на моках була зелена над мертвими `rescue` транспорту.
  describe "transport errors (TransportErrors)" do
    it "a real pooled client against a closed port raises the HTTPX error, not NoMethodError" do
      allow(ENV).to receive(:fetch).with("ALCHEMY_ETHEREUM_RPC_URL").and_return("http://127.0.0.1:1")

      client = described_class.client_for("ALCHEMY_ETHEREUM_RPC_URL")

      expect(client).to be_a(Eth::Client::Http)
      expect { client.get_balance("0x" + "11" * 20) }.to raise_error(HTTPX::ConnectionError)
    end

    it "re-raises the very error the ErrorResponse carries — a timeout stays a timeout" do
      timeout = HTTPX::TimeoutError.new(5, "Timed out after 5 seconds")
      error_response = HTTPX::ErrorResponse.allocate.tap { |r| r.instance_variable_set(:@error, timeout) }
      base = Class.new { define_method(:send_request) { |_payload| error_response.body } }
      client = base.new.extend(described_class::TransportErrors)

      expect { client.send_request("{}") }.to raise_error(HTTPX::TimeoutError) { |e| expect(e).to equal(timeout) }
    end

    it "lets a NoMethodError that is not the gem's ErrorResponse shape through unchanged" do
      base = Class.new { def send_request(_payload) = nil.body }
      client = base.new.extend(described_class::TransportErrors)

      expect { client.send_request("{}") }.to raise_error(NoMethodError, /body/)
    end

    it "lets a NoMethodError without a receiver through unchanged (its #receiver would raise)" do
      base = Class.new { def send_request(_payload) = raise(NoMethodError, "undefined method 'body'") }
      client = base.new.extend(described_class::TransportErrors)

      expect { client.send_request("{}") }.to raise_error(NoMethodError, /body/)
    end
  end

  describe ".reset!" do
    it "clears cached clients" do
      allow(ENV).to receive(:fetch).with("ALCHEMY_ETHEREUM_RPC_URL").and_return("https://eth-rpc.example.com")
      allow(Eth::Client).to receive(:create).and_return(stub_eth_client, stub_eth_client)

      first_client = described_class.client_for("ALCHEMY_ETHEREUM_RPC_URL")
      described_class.reset!
      second_client = described_class.client_for("ALCHEMY_ETHEREUM_RPC_URL")

      expect(first_client).not_to equal(second_client)
    end
  end

  # 🔴 [ARCH.62] Освіження fee. Пул — єдиний, хто знає ENV-ключ клієнта (сам клієнт його не
  # несе, а деривація мережі через `chain_id` уже коштувала 78 падінь), тож і питання «чи це
  # НАШ клієнт» судиться тут. Ключ не зберігається окремо — він уже стоїть в імені thread-local'а.
  describe ".env_key_for / .refresh_fee!" do
    before do
      allow(ENV).to receive(:fetch).with("ALCHEMY_ETHEREUM_RPC_URL").and_return("https://eth-rpc.example.com")
      allow(Eth::Client).to receive(:create).and_return(pooled)
    end

    let(:pooled) { stub_eth_client }

    it "впізнає клієнта, якого сам видав" do
      client = described_class.client_for("ALCHEMY_ETHEREUM_RPC_URL")

      expect(described_class.env_key_for(client)).to eq("ALCHEMY_ETHEREUM_RPC_URL")
    end

    # ⛔ Тотожність, не рівність: питання «чи це ТОЙ САМИЙ обʼєкт», а не «чи схожі».
    it "чужого клієнта НЕ впізнає — і це не помилка, а чесний no-op" do
      described_class.client_for("ALCHEMY_ETHEREUM_RPC_URL")
      foreign = stub_eth_client

      aggregate_failures do
        expect(described_class.env_key_for(foreign)).to be_nil
        expect(described_class.refresh_fee!(foreign)).to be false
        expect(foreign).not_to have_received(:max_fee_per_gas=)
      end
    end

    # Половина політики гірша за її відсутність: cap без tip лишає gem-дефолт 1.01 Gwei.
    it "перенакладає ОБИДВА fee-атрибути, не половину" do
      allow(ENV).to receive(:fetch).with("ETHEREUM_MAX_FEE_GWEI", 100).and_return("500")
      allow(ENV).to receive(:fetch).with("ETHEREUM_PRIORITY_FEE_GWEI", 2).and_return("40")
      client = described_class.client_for("ALCHEMY_ETHEREUM_RPC_URL")

      aggregate_failures do
        expect(described_class.refresh_fee!(client)).to be true
        expect(client).to have_received(:max_fee_per_gas=).with(500 * (10**9)).twice
        expect(client).to have_received(:max_priority_fee_per_gas=).with(40 * (10**9)).twice
      end
    end
  end
end
