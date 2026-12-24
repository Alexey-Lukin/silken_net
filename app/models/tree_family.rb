# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class TreeFamily < ApplicationRecord
  # --- ЗВ'ЯЗКИ ---
  # Захист цілісності: не можна видалити геном, поки живий хоч один його носій
  has_many :trees, dependent: :restrict_with_error

  # --- ВАЛІДАЦІЇ ---
  validates :name, presence: true, uniqueness: true

  # Латинська назва — для глобального аудиту й міжнародних контрактів. Форма шле незаповнене
  # поле як `""`, а для `allow_nil` і для унікального індексу (`IS NOT NULL`) це значення:
  # другий вид без латини діставав «вже використовується» на порожньому полі.
  normalizes :scientific_name, with: ->(name) { name.strip.presence }
  validates :scientific_name, uniqueness: true, allow_nil: true

  # --- JSONB PROPERTIES (The TinyML Support) ---
  # Гнучкі властивості для специфічного аналізу кожної породи
  # [ARCH.102 ⚖️ 08-20] `sap_flow_index` ЗНЯТО: єдиний алгоритмічний споживач
  # (pest-множник) демонтовано 08-16 разом із вердиктами, і поле лишалось
  # фікцією без одиниць та літературного якоря, яку адмін мусив вигадувати.
  # [FW.66] `optimal_z_target` знято тим самим кроком, що й пару `critical_z_*`:
  # його читала лише видача смуги FW.8. Історичні ключі в jsonb нешкідливі.
  store_accessor :biological_properties,
                 :bark_thickness,
                 :foliage_density,
                 :fire_resistance_rating

  # [ВИПРАВЛЕНО: Типізація JSONB-полів]:
  # Виганяємо "Data Type Phantom" — гарантуємо, що параметри для TinyML є числами
  validates :bark_thickness, :foliage_density,
            numericality: true,
            allow_nil: true
  # Поріг, вищий за межу прийому температури, мовчки вимикав би пожежну тривогу всієї породи.
  validates :fire_resistance_rating,
            numericality: { less_than_or_equal_to: TelemetryUnpackerService::SAFE_TEMP_RANGE.max },
            allow_nil: true

  # --- КОЛБЕКИ ---
  # [ARCH.84] `store_accessor` кладе в JSONB рівно те, що приїхало з форми, — а з
  # HTML-форми приїжджає РЯДОК. Звідси дві незалежні поломки, і обидві живі:
  #
  # (1) порожній `<input type="number">` шле `""`, тож `allow_nil` вище не
  #     спрацьовує (порожній рядок не `nil`) і кожна ОПЦІЙНА властивість ставала
  #     де-факто обовʼязковою: єдиний UI-шлях завести породу відповідав 422
  #     «is not a number». `normalizes` сюди не дістає — виміряно: воно працює над
  #     справжніми атрибутами, а `store_accessor` ним не є (клас `Organization#locale`).
  #
  # (2) заповнене поле осідає рядком, а `AlertDispatchService` ним АРИФМЕТИЧИТЬ:
  #     `temperature_c >= fire_resistance_rating` кидає `ArgumentError`. Виміряно
  #     рантаймом, і ціна не там, де здається: виняток ловить сусідній
  #     `rescue ArgumentError` в `UnpackTelemetryWorker` і пише в лог «Корупція
  #     Base64 від <gateway>» — тобто провина приписується шлюзу за те, що
  #     адміністратор увів у довідник, і жоден слід не веде до причини.
  #
  # ⚠️ Звужено до РЯДКІВ навмисно: `compact_blank` зʼїв би й `false`, тож майбутня
  # булева властивість зникала б мовчки при кожному збереженні.
  before_validation :normalize_biological_properties

  # --- СКОУПИ ---
  scope :alphabetical, -> { order(name: :asc) }

  # --- МЕТОДИ (The Lens of Truth) ---

  # Назва для відображення в UI та міжнародних контрактах
  # Формат: "Quercus robur (Дуб звичайний)" або просто "Дуб звичайний"
  def display_name
    if scientific_name.present?
      "#{scientific_name} (#{name})"
    else
      name
    end
  end

  private

  def normalize_biological_properties
    return if biological_properties.blank?

    self.biological_properties = biological_properties.filter_map { |key, value|
      # Число/`nil`/boolean — не наша справа: нормалізуємо лише те, що приїхало
      # рядком, тобто рівно вантаж HTML-форми.
      next [ key, value ] unless value.is_a?(String)
      next if value.blank?

      # ⚠️ `to_f` тут був би НАЙГІРШИМ можливим ліком: «abc» стало б `0.0`, тобто
      # `numericality` перестала б скаржитись, а поріг пожежі став би нулем.
      # `Integer`/`Float` з `exception: false` лишають нечисловий рядок як є —
      # і валідація доповідає про нього, як і мусить.
      [ key, Integer(value, exception: false) || Float(value, exception: false) || value ]
    }.to_h
  end
end
