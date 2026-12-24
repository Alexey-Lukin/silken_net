# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# SystemParameter — protocol constants store (admin-set).
#
# Stores protocol parameters with cached lookups and fallback to default values.
# Writers: `db/seeds.rb` (dev/test, and the canopy reseed) and the console
# (`SystemParameter.set(key, value, source: "admin")`). The on-chain DAO path
# (ProtocolParameters.sol + a sync worker) was cut with block W4 (01_03 §4 ⊕ «П4 — W4»,
# 2026-12-03); the emission and Dynamic Tax keys, their declared bounds (`BOUNDS`) and the
# production bootstrap that seeded two of them (`governance:seed_parameters`) went with
# block W1 (⊕ «П4 — W1», 2026-12-04). A row may still carry its own `min_value`/`max_value`.
#
# Usage:
#   SystemParameter.current(:tree_silence_threshold_hours, default: 24)
#
# See: docs/04_01_Data_Models_and_Entities.md § SystemParameter
class SystemParameter < ApplicationRecord
  CACHE_TTL = 24.hours
  CACHE_KEY_PREFIX = "system_parameter"

  # ⛔ No Lorenz keys here — the Lorenz constants are bit-identical with the flashed
  # firmware (FW.7, 03_04 §1.2) and are not parameters at all (04_01 §7, the SystemParameter card).
  VALUE_TYPES = %w[integer float decimal string boolean json].freeze
  # `tokenomics`/`insurance` знято з їхніми ключами (W1/W3, DOC-T.131); `lorenz` і `hardware` — без
  # жодного писача (`lorenz` суперечив ⛔ вище; його тримала лише фікстура). `minting` лишився —
  # під ним сіється поріг газу якоря `oracle_min_balance_eth` (назва старша за зріз).
  CATEGORIES = %w[
    minting alerts general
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

  validate :value_within_bounds

  after_commit :invalidate_cache

  # [ARCH.57] Зміна протокольного параметра = економічно-привілейований акт (governance).
  # Create (seeds/bootstrap) свідомо не аудитується — привілейована межа = мутація значення.
  include Auditable
  after_update_commit :record_parameter_change_audit, if: :saved_change_to_value?

  scope :by_category, ->(cat) { where(category: cat) }

  # Primary API: fetch a parameter with cached lookup and default fallback.
  #
  #   SystemParameter.current(:tree_silence_threshold_hours, default: 24)
  #
  # Returns the typed value, or the default if the key is not found or its numeric value is unreadable.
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
      typed = find_by(key: key)&.typed_value
      typed.nil? ? MISS_SENTINEL : typed
    end

    cached == MISS_SENTINEL ? default : cached
  end

  # Bulk fetch multiple parameters at once. Returns a Hash.
  #
  #   SystemParameter.current_values(tree_silence_threshold_hours: 24, oracle_min_balance_eth: 0.01)
  #   # => { tree_silence_threshold_hours: 24, oracle_min_balance_eth: 0.01 }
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

  # Returns the value coerced to the declared value_type; nil — a value that does not read as its numeric type.
  def typed_value
    case value_type
    when "integer" then number&.to_i
    when "float" then number&.to_f
    when "decimal" then number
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

  # Одна читанка на межі й на читача: `to_f` бачив у «0,05» нуль, а межі — «не число» і мовчки пропускали. Дріб у
  # `integer` — з того ж роду: межі судили б 0.5, а читач дістав би нуль.
  def number
    parsed = BigDecimal(value, exception: false)
    parsed if parsed&.finite? && (value_type != "integer" || parsed.frac.zero?)
  end

  def value_within_bounds
    if number.nil?
      errors.add(:value, "must be a valid #{value_type} (no comma, no spaces)") if value_type.in?(%w[integer float decimal])
      return
    end

    if min_value.present? && number < min_value
      errors.add(:value, "must be >= #{min_value}")
    end

    if max_value.present? && number > max_value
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
