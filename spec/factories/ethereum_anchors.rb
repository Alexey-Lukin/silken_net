# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

FactoryBot.define do
  factory :ethereum_anchor do
    state_root { SecureRandom.hex(32) }
    chain_hash { SecureRandom.hex(16) }
    anchored_at { Time.current }
    # Merkle-якір (`root_version` 1 — єдина версія): tier2 мусить мати клітинку агрегату.
    window_to { anchored_at - Mrv::WINDOW_GRACE }
    subtree_roots { [ { "kind" => "aggregate", "root" => SecureRandom.hex(32), "chain_heads" => [] } ] }
    status { :pending }

    trait :sent do
      status { :sent }
      tx_hash { "0x#{SecureRandom.hex(32)}" }
    end

    trait :confirmed do
      status { :confirmed }
      tx_hash { "0x#{SecureRandom.hex(32)}" }
      block_number { rand(10_000_000..20_000_000) }
      gas_used { rand(21_000..100_000) }
    end

    trait :failed do
      status { :failed }
      error_message { "Transaction reverted" }
    end
  end
end
