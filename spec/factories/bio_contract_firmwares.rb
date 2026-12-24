# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

FactoryBot.define do
  factory :bio_contract_firmware do
    sequence(:version) { |n| "0.0.#{n}" } # не «N.0.0»: такі версії зашиті у спеках, і збіг валив би їх за порядком
    bytecode_payload { "AABBCCDD" }
    wire_era { "ecb" }
    is_active { false }
    target_hardware_type { "Tree" } # те, що шле форма; без типу диспетчер не розгортає
    tree_family { nil }
    compatible_hardware_versions { [] }

    trait :active do
      is_active { true }
    end

    trait :for_tree do
      target_hardware_type { "Tree" }
    end

    trait :for_gateway do
      target_hardware_type { "Gateway" }
    end

    trait :for_family do
      tree_family
    end

    trait :with_hardware_versions do
      compatible_hardware_versions { %w[v1.0 v1.1 v2.0] }
    end
  end
end
