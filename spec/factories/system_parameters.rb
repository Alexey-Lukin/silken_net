# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

FactoryBot.define do
  factory :system_parameter do
    sequence(:key) { |n| "param_#{n}" }
    value { "10.0" }
    value_type { "float" }
    category { "general" }
    source { "default" }
    description { "Test parameter" }

    trait :lorenz_sigma do
      key { "lorenz_sigma" }
      value { "10.0" }
      value_type { "float" }
      category { "lorenz" }
      min_value { 5.0 }
      max_value { 30.0 }
      description { "Lorenz attractor σ (sigma) parameter" }
    end

    trait :lorenz_rho do
      key { "lorenz_rho" }
      value { "28.0" }
      value_type { "float" }
      category { "lorenz" }
      min_value { 10.0 }
      max_value { 50.0 }
      description { "Lorenz attractor ρ (rho) parameter" }
    end

    trait :boolean_param do
      key { "feature_flag" }
      value { "true" }
      value_type { "boolean" }
      category { "general" }
    end

    trait :json_param do
      key { "json_config" }
      value { '{"enabled":true,"threshold":0.5}' }
      value_type { "json" }
      category { "general" }
    end

    trait :from_governance do
      source { "governance" }
    end

    trait :from_admin do
      source { "admin" }
    end
  end
end
