# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "digest"
require "bigdecimal"

class TinyMlModel < ApplicationRecord
  include OtaChunkable

  # --- КОНСТАНТИ ---
  # Допустимі формати вагових файлів для STM32 TinyML
  MODEL_FORMATS = %w[tflite edge_impulse onnx c_array].freeze

  # --- ЗВ'ЯЗКИ ---
  # Дерева, прив'язані до моделі. ⚠️ [HW.30] На Солдаті моделі немає (пʼєзо
  # зрізано) — це актив без носія на пристрої, інференсу тут не відбувається (04_01).
  has_many :trees, dependent: :nullify
  # Специфікація породи (Акустика дуба != Акустика сосни)
  belongs_to :tree_family, optional: true

  # --- СТРУКТУРОВАНІ ДАНІ ---
  # Параметри: { input_shape: [1, 64], quantized: true }
  store_accessor :metadata, :input_shape

  # --- ВАЛІДАЦІЇ ---
  validates :version, presence: true, uniqueness: true
  validates :binary_weights_payload, presence: true

  # 256KB — це межа для стабільного OTA-циклу в складних погодних умовах
  validates :binary_weights_payload, length: { maximum: 256.kilobytes }

  # [Weights Layout]: Формат моделі (tflite, edge_impulse, onnx, c_array)
  validates :model_format, inclusion: { in: MODEL_FORMATS }, allow_nil: true

  # [Compatibility Gap]: Семантичне версіонування прошивки (напр. "v2.1.0")
  validates :min_firmware_version, format: {
    with: /\Av?\d+\.\d+\.\d+(-[a-zA-Z0-9.]+)?\z/,
    message: "має відповідати формату семантичного версіонування (напр. v2.1.0)"
  }, allow_nil: true

  # [Phased Diffusion]: Відсоток розгортання (0–100)
  validates :rollout_percentage, numericality: {
    only_integer: true,
    greater_than_or_equal_to: 0,
    less_than_or_equal_to: 100
  }

  # [Inference Confidence]: BigDecimal валідація для критичних порогів
  validate :validate_decimal_precision_fields

  # --- КОЛБЕКИ ---
  before_save :generate_checksum, if: :binary_weights_payload_changed?

  # --- СКОУПИ ---
  scope :active, -> { where(is_active: true) }
  scope :latest, -> { order(version: :desc) }
  scope :drifting, -> { where("false_positive_rate > ?", 0.15) }

  # = :::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
  # ВПЕВНЕНІСТЬ ОРАКУЛА (Inference Confidence — BigDecimal Bridge)
  # = :::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

  # BigDecimal для accuracy_score, щоб уникнути похибок Float при порівнянні.
  # Повертає nil для непарсабельних значень — їх ловить
  # `validate_decimal_precision_fields` і додає `:must_be_numeric`.
  def accuracy_score
    val = metadata&.dig("accuracy_score")
    return nil if val.nil?
    BigDecimal(val.to_s)
  rescue ArgumentError, TypeError
    nil
  end

  def accuracy_score=(value)
    self.metadata = (metadata || {}).merge("accuracy_score" => value&.to_s)
  end

  # BigDecimal для threshold — детермінований поріг P(anomaly); читача в app/ немає й не було — тригером EwsAlert він не був ніколи
  def threshold
    val = metadata&.dig("threshold")
    return nil if val.nil?
    BigDecimal(val.to_s)
  rescue ArgumentError, TypeError
    nil
  end

  def threshold=(value)
    self.metadata = (metadata || {}).merge("threshold" => value&.to_s)
  end

  # = :::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
  # MODEL DRIFT TRACKING (Feedback Loop)
  # = :::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

  # Реєстрація результату передбачення для drift tracking.
  # confirmed: true — модель була права, false — хибне спрацювання.
  def record_prediction!(confirmed:)
    increment!(:total_predictions)
    increment!(:confirmed_predictions) if confirmed
    recalculate_drift_metrics!
  end

  # Перерахунок drift метрик на основі накопичених даних.
  #
  # ⚠ Семантика стовпців:
  #   `true_positive_rate`  фактично зберігає **accuracy**  (correct ÷ total)
  #   `false_positive_rate` фактично зберігає **error_rate** (1 − accuracy)
  #
  # Це не статистичні TPR/FPR (для них треба окремо TP/FP/TN/FN — модель
  # їх не розрізняє, лише сумарне "confirmed" vs "total"). Імена колонок
  # лишилися від ранньої схеми; зміна імен потребує міграції + RR на API.
  # Поки використовуємо їх як accuracy/error_rate і документуємо це
  # експліцитно — `drifting?` нижче інтерпретує false_positive_rate як
  # "error rate above 15%".
  def recalculate_drift_metrics!
    return if total_predictions.zero?

    accuracy   = confirmed_predictions.to_f / total_predictions
    error_rate = 1.0 - accuracy

    update_columns(
      true_positive_rate: accuracy.round(4),
      false_positive_rate: error_rate.round(4),
      drift_checked_at: Time.current
    )
  end

  # Read-only API з точним іменем — для blueprints / UI / governance.
  # Стовпці залишаються старі (true_positive_rate / false_positive_rate),
  # але read-side віддає правдиві імена.
  def accuracy
    true_positive_rate&.to_f
  end

  def error_rate
    false_positive_rate&.to_f
  end

  # Чи модель демонструє drift (деградацію якості)? Поріг 15% помилок.
  def drifting?
    false_positive_rate.present? && false_positive_rate > BigDecimal("0.15")
  end

  # = :::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
  # БІНАРНИЙ МІСТОК (The Binary Bridge)
  # = :::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

  def binary_payload
    binary_weights_payload
  end

  # Alias for OtaPackagerService compatibility (BioContractFirmware uses binary_sha256)
  def binary_sha256
    @binary_sha256 ||= checksum || Digest::SHA256.hexdigest(binary_payload.to_s)
  end

  def payload_size
    binary_payload&.bytesize || 0
  end

  # = :::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
  # СУМІСНІСТЬ (The Compatibility Gate)
  # = :::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

  # Перевіряє, чи сумісна модель з поточною активною прошивкою BioContractFirmware.
  # Повертає true, якщо min_firmware_version не задано або прошивка >= min_firmware_version.
  def firmware_compatible?(firmware_version)
    return true if min_firmware_version.blank?

    Gem::Version.new(sanitize_version(firmware_version)) >= Gem::Version.new(sanitize_version(min_firmware_version))
  end

  # = :::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
  # ДЕПЛОЙМЕНТ (The Phased Awakening)
  # = :::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

  # Поступове розгортання моделі (Phased Diffusion).
  # percentage: 1–100 — частка пристроїв для оновлення.
  def activate!(percentage: 100)
    clamped = percentage.to_i.clamp(1, 100)

    transaction do
      # Деактивуємо застарілі знання для цієї породи. ⛔ Не себе: на наступній хвилі прапорець у памʼяті вже true, тож
      # `update!` його не допише, і модель вимкнула б власним розгортанням саму себе.
      self.class.where(tree_family_id: tree_family_id).active.where.not(id: id).update_all(is_active: false)
      update!(is_active: true, rollout_percentage: clamped)

      Rails.logger.info "🧠 [TinyML] Модель #{version} активована (#{clamped}%). Готовність до OTA-дифузії."
    end
  end

  private

  def generate_checksum
    # SHA256 гарантує, що жоден біт не був пошкоджений при завантаженні
    self.checksum = Digest::SHA256.hexdigest(binary_weights_payload)
  end

  # Нормалізація версії: "v2.1.0-silken" → "2.1.0" для Gem::Version порівняння
  def sanitize_version(ver)
    ver.to_s.sub(/\Av/i, "").split("-").first
  end

  # Валідація числових полів metadata як коректних десяткових значень
  def validate_decimal_precision_fields
    { accuracy_score: "accuracy_score", threshold: "threshold" }.each do |method, field|
      raw = metadata&.dig(field)
      next if raw.nil?

      begin
        val = BigDecimal(raw.to_s)
      rescue ArgumentError, TypeError
        errors.add(method, :must_be_numeric)
        next
      end

      if val.negative? || val > 1
        errors.add(method, :must_be_in_unit_range)
      end
    end
  end
end
