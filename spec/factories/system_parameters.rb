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

    trait :probe_float do
      key { "probe_float" }
      value { "10.0" }
      value_type { "float" }
      category { "general" }
      min_value { 5.0 }
      max_value { 30.0 }
      description { "Float probe parameter" }
    end

    trait :probe_float_wide do
      key { "probe_float_wide" }
      value { "28.0" }
      value_type { "float" }
      category { "general" }
      min_value { 10.0 }
      max_value { 50.0 }
      description { "Float probe parameter (wide bounds)" }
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
