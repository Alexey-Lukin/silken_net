# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"
require "eth"

RSpec.describe Web3::OracleSigner do
  # [SEC.17] Пін таблиці role → ENV. Таблиця дублюється тут НАВМИСНО: гейт, що читав би
  # мапу з самого коду, стверджував би ту саму помилку, що й код. Дублікат ловить і
  # copy-paste (дві ролі на одному ENV тихо колапсують в один ключ), і
  # переїзд ролі на чужу змінну.
  # ⊕ [DOC-T.131 · W1] Роль `:minter` і її KMS-вісь знято разом із мінтом; лишається `:anchor`.
  def self.role_env_table
    {
      anchor:   "ETHEREUM_ANCHOR_PRIVATE_KEY"
    }.freeze
  end

  let(:key_double) { instance_double(Eth::Key) }
  let(:private_key) { "0x#{'a' * 64}" }

  before do
    allow(Eth::Key).to receive(:new).and_return(key_double)
    allow(ENV).to receive(:fetch).and_call_original
  end

  describe ".for" do
    role_env_table.each do |role, env_name|
      it "derives :#{role} from #{env_name}" do
        allow(ENV).to receive(:fetch).with(env_name).and_return(private_key)

        signer = described_class.for(role)

        aggregate_failures do
          expect(ENV).to have_received(:fetch).with(env_name)
          expect(signer).to be_a(Web3::LocalEnvSigner)
        end
      end
    end

    # ⊕ [W1] A retired role must fail loudly, never resolve to the surviving key.
    it "refuses the retired :minter role instead of resolving it to the anchor key" do
      expect { described_class.for(:minter) }.to raise_error(ArgumentError, /Невідома signer-роль.*minter/)
    end

    it "raises ArgumentError on an unknown role (the case's else-branch)" do
      expect { described_class.for(:treasury) }
        .to raise_error(ArgumentError, /Невідома signer-роль.*treasury/)
    end

    # INF.12 fail-loud: ENV.fetch without a default. The key must be read BEFORE the key
    # object is built — burning_service_spec pins exactly that ordering downstream
    # («does NOT fall back to the retired ORACLE_PRIVATE_KEY»).
    it "lets a missing ENV var raise KeyError before any key is derived" do
      allow(ENV).to receive(:fetch).with("ETHEREUM_ANCHOR_PRIVATE_KEY")
        .and_raise(KeyError, 'key not found: "ETHEREUM_ANCHOR_PRIVATE_KEY"')

      expect { described_class.for(:anchor) }.to raise_error(KeyError, /ETHEREUM_ANCHOR_PRIVATE_KEY/)
      expect(Eth::Key).not_to have_received(:new)
    end
  end

  describe ".address_for (the read-only consumer's form)" do
    it "returns nil when a role has NEITHER backend — «not activated», not a KeyError" do
      stub_const("ENV", ENV.to_h.except("ETHEREUM_ANCHOR_PRIVATE_KEY"))

      expect(described_class.address_for(:anchor)).to be_nil
    end

    it "returns the ENV-keyed signer's address verbatim when the key is present" do
      address = Eth::Address.new("0x#{'d' * 40}")
      allow(key_double).to receive(:address).and_return(address)
      stub_const("ENV", ENV.to_h.merge("ETHEREUM_ANCHOR_PRIVATE_KEY" => private_key))

      expect(described_class.address_for(:anchor)).to equal(address)
    end
  end
end
