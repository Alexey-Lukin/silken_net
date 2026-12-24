# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [ARCH.45 · ARCH.59] Повтори черги `uplink` — за ТРИВАЛІСТЮ, не за лічильником. Прийому досить Redis: демон
# ставить батч у чергу, відповідає 2.04, і Королева стирає його зі свого кешу — тож відмова бази, довша за бюджет
# повторів, складає вже підтверджені кадри в DeadSet, звідки сам не вертається ніхто. Лічильник 2–3 давав
# 31–119 с проти 11–16 хв справжнього відновлення (`06_06 §6`).
module UplinkRetryPolicy
  extend ActiveSupport::Concern

  # Ніч без нагляду. ⛔ Не «доба»: пауза Sidekiq росте як count⁴, і на добі остання спроба виходила б за 25 год —
  # далі за одноразовий ключ device-event (`DeviceEventWorker::NONCE_TTL`); звідси вона — не пізніше 17,2 год.
  # Довше тримає DeadSet, і повтор звідти — крок рунбука (`06_06 §5.1`).
  RETRY_WINDOW = 16.hours

  # База не відповідає — питаємо рівно, а не дедалі рідше: інакше після годинної відмови батч чекав би ще
  # десятки хвилин, а пожежний кадр у ньому — без тривоги. Решта помилок — на паузі Sidekiq: битий батч
  # щопʼять хвилин не повторюють.
  DATABASE_DOWN_PAUSE_S = 300

  included do
    sidekiq_options retry_for: RETRY_WINDOW
    sidekiq_retry_in { |_count, error| DATABASE_DOWN_PAUSE_S if error.is_a?(ActiveRecord::ConnectionNotEstablished) }
  end
end
