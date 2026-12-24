# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

FactoryBot.define do
  factory :ews_alert do
    cluster
    tree
    severity { :medium }
    alert_type { :severe_drought }
    status { :active }
    message_key { "hydrological_stress" }

    # [E.64 ⚖️ 2026-09-05] ⛔ Не повертати сюди `attractor_destabilised`: його серверну
    # гілку знято як Z-похідний вердикт про здоровʼя, тож фабрика з ним будувала б
    # стан, якого продакшн більше не породжує (клас «фікстура пінить недосяжне»).
    # ⚠️ [FW.66 (Б)] З того самого класу тепер і `hydrological_stress`: пристрійний
    # status-гейт посухи знято, і авто-писача в `severe_drought` немає. Фабрика лишає
    # його свідомо — і ДЕФОЛТОМ вище, і трейтом нижче: це вхід споживачів (страхування ·
    # dClimate · полив), що чекають писача з прямих сигналів (E.64), а не твердження, що
    # продакшн його пише.
    trait :drought do
      severity { :medium }
      alert_type { :severe_drought }
      message_key { "hydrological_stress" }
      message_params { {} }
    end

    trait :fire do
      severity { :critical }
      alert_type { :fire_detected }
      message_key { "fire_detected" }
      message_params { { temperature_c: 61.0, fire_limit: 60 } }
    end

    # Новий вогонь у рядку незакритої старої тривоги — форма `AlertDispatchService.repeat_fire_alarm!`; `created_at`
    # лишається від старої, тож його задає приклад.
    trait :fire_recurred do
      fire
      transient do
        crossed_at { 1.hour.ago }
        announced_at { crossed_at }
      end
      message_key { "fire_recurred" }
      message_params do
        { temperature_c: 85, fire_limit: 60, crossed_at: crossed_at.utc.iso8601, announced_at: announced_at.utc.iso8601(6) }
      end
    end
  end
end
