# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# SystemParameter — protocol constants store (admin-set).
#
# Stores protocol parameters with cached lookups and fallback to default values.
# Writers: `db/seeds.rb` (dev/test, and the canopy reseed), the production bootstrap
# `governance:seed_parameters` (OPS.38 — not DAO, despite the namespace) and the
# console (`SystemParameter.set(key, value, source: "admin")` — the bootstrap overwrites
# ITS two rows, dynamic_tax_rate and insurance_pool_threshold, on every deploy while they
# are still on source "default"). Bounded keys take their bounds from BOUNDS on EVERY
# write (`before_validation`), so a console create cannot land without them. The on-chain
# DAO path (ProtocolParameters.sol + a sync worker) was cut with block W4
# (01_03 §4 ⊕ «П4 — W4», 2026-12-03); there is no on-chain writer any more.
#
# Usage:
#   SystemParameter.current(:emission_threshold, default: 10_000)
#   SystemParameter.current(:dynamic_tax_rate, default: 0.02)
#
# See: docs/04_01_Data_Models_and_Entities.md § SystemParameter
class SystemParameter < ApplicationRecord
  CACHE_TTL = 24.hours
  CACHE_KEY_PREFIX = "system_parameter"

  # One home of the BOUNDS (value_type · category · min · max) of the keys that were
  # on-chain-governed until block W4. Every write applies it (`before_validation
  # :apply_declared_bounds` — the console `set`, the bootstrap, the seeds), so the row's
  # min/max columns are derived, never a second home: no copy to drift (00_06 §2) and no
  # parity gate needed. Before W4 the sync worker carried the bounds into every write;
  # without this callback a console create would land with the DB defaults (string ·
  # general · no bounds) — the hole the W4 adversary caught. `min`/`max` are
  # safety bounds against mis-scale (an 18-decimals slip, a nonsense value): an
  # out-of-bounds write fails validation and the previous value stays in force.
  # ⛔ No Lorenz keys here — the Lorenz constants are bit-identical with the flashed
  # firmware (FW.7) and are not parameters at all (03_04 §1.2).
  BOUNDS = {
    # W1 — minting / Dynamic Tax
    emission_threshold:       { value_type: "integer", category: "tokenomics", min: 1_000,  max: 100_000 },
    dynamic_tax_rate:         { value_type: "decimal", category: "minting",    min: 0,      max: 0.10 },
    insurance_pool_threshold: { value_type: "integer", category: "insurance",  min: 10_000, max: 1_000_000 },
    # W2 — slashing (05_05 §3)
    slash_threshold:          { value_type: "float",   category: "alerts",     min: 0.05,   max: 1.0 },
    stress_threshold:         { value_type: "float",   category: "alerts",     min: 0.65,   max: 1.0 }, # [E.64] floor above every stress-seam output (§7 «Z alone never slashes»)
    slash_gamma:              { value_type: "float",   category: "alerts",     min: 1.0,    max: 3.0 },
    slash_penalty_factor_max: { value_type: "float",   category: "alerts",     min: 1.0,    max: 5.0 }
  }.freeze

  # Attributes a writer merges into a row for a bounded key.
  def self.bounds_attrs(key)
    b = BOUNDS.fetch(key.to_sym)
    { value_type: b[:value_type], category: b[:category], min_value: b[:min], max_value: b[:max] }
  end

  VALUE_TYPES = %w[integer float decimal string boolean json].freeze
  CATEGORIES = %w[
    lorenz tokenomics minting alerts hardware insurance general
  ].freeze
  # "governance" — legacy source of rows synced on-chain before W4; no writer since.
  SOURCES = %w[default admin governance].freeze

  belongs_to :updated_by, class_name: "User", optional: true

  validates :key, presence: true, uniqueness: true,
                  format: { with: /\A[a-z][a-z0-9_]*\z/, message: "must be snake_case" }
  validates :value, presence: true
  validates :value_type, presence: true, inclusion: { in: VALUE_TYPES }
  validates :category, presence: true, inclusion: { in: CATEGORIES }
  validates :source, presence: true, inclusion: { in: SOURCES }

  before_validation :apply_declared_bounds
  validate :value_within_bounds, if: -> { min_value.present? || max_value.present? }

  after_commit :invalidate_cache

  # [ARCH.57] Зміна протокольного параметра = економічно-привілейований акт (governance).
  # Create (seeds/bootstrap) свідомо не аудитується — привілейована межа = мутація значення.
  include Auditable
  after_update_commit :record_parameter_change_audit, if: :saved_change_to_value?

  scope :by_category, ->(cat) { where(category: cat) }

  # Primary API: fetch a parameter with cached lookup and default fallback.
  #
  #   SystemParameter.current(:slash_gamma, default: 1.3)
  #
  # Returns the typed value or the default if the key is not found.
  # Cache TTL: 24 hours (invalidated on update via after_commit).
  #
  # NB: `Rails.cache.fetch(cache_key) { … }` (single round-trip) замість
  # exist?+read+write — усуває TOCTOU race коли запис expires між exist?
  # і read (тоді read повертає nil, що б приймалося як "є в кеші → повернути").
  # `MISS_SENTINEL` кешує missing keys теж, щоб не бомбити find_by на
  # кожному `SystemParameter.current(:nonexistent_key)` виклику.
  MISS_SENTINEL = :__sysparam_miss__

  def self.current(key, default: nil)
    key = key.to_s
    cache_key = cache_key_for(key)

    cached = Rails.cache.fetch(cache_key, expires_in: CACHE_TTL) do
      record = find_by(key: key)
      record ? record.typed_value : MISS_SENTINEL
    end

    cached == MISS_SENTINEL ? default : cached
  end

  # Bulk fetch multiple parameters at once. Returns a Hash.
  #
  #   SystemParameter.current_values(slash_gamma: 1.3, slash_penalty_factor_max: 2.0)
  #   # => { slash_gamma: 1.3, slash_penalty_factor_max: 2.0 }
  def self.current_values(**defaults)
    defaults.each_with_object({}) do |(key, default_val), result|
      result[key] = current(key, default: default_val)
    end
  end

  # Update or create a parameter with audit trail.
  def self.set(key, value, updated_by: nil, **attrs)
    record = find_or_initialize_by(key: key.to_s)
    record.assign_attributes(
      value: value.to_s,
      updated_by: updated_by,
      **attrs
    )
    record.save!
    record
  end

  # Returns the value coerced to the declared value_type.
  def typed_value
    case value_type
    when "integer" then value.to_i
    when "float" then value.to_f
    when "decimal" then BigDecimal(value)
    when "boolean" then ActiveModel::Type::Boolean.new.cast(value)
    when "json" then JSON.parse(value)
    else value
    end
  end

  private

  # [ARCH.57] organization_id: nil → ГЛОБАЛЬНИЙ ланцюг (параметри org-less).
  def record_parameter_change_audit
    from, to = saved_change_to_value
    record_audit_trail!(
      action: "system_parameter_changed",
      organization_id: nil,
      user_id: updated_by_id,
      metadata: { key: key, from: from, to: to, source: source }
    )
  end

  def apply_declared_bounds
    return unless key.present? && BOUNDS.key?(key.to_sym)

    assign_attributes(self.class.bounds_attrs(key))
  end

  def value_within_bounds
    # `return` усередині `begin…end` у контексті ПРИСВОЄННЯ читається так, ніби
    # він віддає значення змінній, — насправді він виходить із методу. Розводимо
    # два наміри явно: rescue дає `nil`, вихід стоїть окремим рядком.
    numeric = begin
      BigDecimal(value)
    rescue ArgumentError, TypeError
      nil
    end
    return if numeric.nil?

    if min_value.present? && numeric < min_value
      errors.add(:value, "must be >= #{min_value}")
    end

    if max_value.present? && numeric > max_value
      errors.add(:value, "must be <= #{max_value}")
    end
  end

  def invalidate_cache
    Rails.cache.delete(self.class.cache_key_for(key))
  end

  def self.cache_key_for(key)
    "#{CACHE_KEY_PREFIX}:#{key}"
  end
end
