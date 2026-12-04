# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

FactoryBot.define do
  factory :organization do
    sequence(:name) { |n| "Test Organization #{n}-#{SecureRandom.hex(4)}" }
    sequence(:billing_email) { |n| "billing#{n}@example.org" }

    trait :forest_fund do
      name { "Cherkasy Forest Fund" }
      billing_email { "billing@cherkasyforest.org" }
    end
  end
end
