# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# = ===================================================================
# 🔧 SIDEKIQ PRO/ENTERPRISE SHIMS (Development & Test Compatibility)
# = ===================================================================
# Дає `Sidekiq::Batch` коду, що досі його викликає: гемів sidekiq-pro і sidekiq-ent
# немає в жодному середовищі.
#
# ⚖️ 2026-12-17 (ARCH.59): Pro і Enterprise не купуємо — шим-шар зрізається класами,
# споживачі першими; `Limiter` і ключі `unique_for`/`expires_in` уже знято, лишився
# `Batch`, і цей файл іде разом із ним. 🔴 Колбек `Batch` — не enforcement, а ГІЛКА
# ТРАКТУ, тож без гема вона не виконується взагалі — `04_02 §11` DOC-R.10.

# --- Sidekiq Pro: Batch API ---
# Оркестрація груп воркерів з колбеками (on_success, on_complete, on_death).
# Використовується InsightGeneratorOrchestratorWorker (грошовий двійник TokenomicsEvaluatorWorker
# знято зрізом W1, DOC-T.131).
unless defined?(Sidekiq::Batch)
  module Sidekiq
    class Batch
      attr_accessor :description
      attr_reader :bid

      def initialize
        @bid = SecureRandom.hex(8)
        @callbacks = []
      end

      # Реєстрація колбеків: :success, :complete, :death
      def on(event, klass, options = {})
        @callbacks << { event: event.to_sym, klass: klass, options: options }
      end

      # Блок, що визначає джоби цього батчу.
      # В продакшені Sidekiq Pro відстежує всі enqueued джоби всередині блоку.
      def jobs
        yield
      end

      # Доступ до зареєстрованих колбеків (для тестування)
      def callbacks
        @callbacks
      end

      # Status API для колбеків
      class Status
        attr_reader :bid

        def initialize(bid)
          @bid = bid
        end

        def total = 0
        def failures = 0
        def pending = 0
        def complete? = true
      end
    end
  end
end
