# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# = ===================================================================
# 🧠 INSIGHT BATCH CALLBACKS (Sidekiq Pro Batch Orchestration)
# = ===================================================================
# [A-3: Wiki 04_02 §11 — Sidekiq Batch для покластерної обробки]
#
# Колбеки, що спрацьовують після завершення батчу GenerateClusterInsightWorker.
#
# Sidekiq Pro гарантує:
# - on_success: спрацює ТІЛЬКИ якщо ВСІ джоби батчу виконані успішно
# - on_complete: спрацює коли всі джоби завершились (включаючи failed)
#
# Цей колбек:
# 1. Запускає ClusterHealthCheckWorker для аудиту NaaS-контрактів
#
# ⛔ Тут доти стояв другий пункт — fan-out страхового оракула: ARCH.59 (2026-08-25)
# переніс його в `ClusterHealthCheckWorker`, зріз W3 (2026-12-02) зняв цілком. Урок
# лишається для будь-якої ланки: цей колбек у проді не виконується (шим
# `Sidekiq::Batch`, `sidekiq-pro` поза Gemfile — DOC-R.10), тож єдиний enqueue-сайт,
# поставлений тут, мовчить рівно тоді, коли потрібен; воркер нижче має власний
# cron-дублер.
#
# ⛔ Тут доти стояв третій пункт — «Очищує старі TelemetryLog записи (>7 днів)».
# Механізм знято ⚖️ 2026-08-21: рядкове видалення телеметрії заборонене, єдиний
# легітимний ретеншн — дроп партицій ([ARCH.70]). Коментар пережив свій код на
# два дні; носій `spec/quality/telemetry_retention_home_spec.rb` цього не ловить
# за побудовою — він сканує `delete_all`, а не прозу.
class InsightBatchCallbacks
  # Спрацьовує коли ВСІ GenerateClusterInsightWorker джоби успішно завершились.
  # Гарантує, що аудит контрактів запускається тільки після повної агрегації.
  #
  # @param status [Sidekiq::Batch::Status] статус батчу (bid, total, failures)
  # @param options [Hash] параметри, передані при реєстрації колбека
  def on_success(status, options)
    date_string = options["date"]

    Rails.logger.info "✅ [Insight Batch] Батч #{status.bid} завершено успішно. " \
                      "Дата: #{date_string}. Запуск перерахунку здоровʼя кластерів..."

    # Перерахунок `health_index` і звірка лічильника дерев. Fan-out страхового оракула
    # знято зрізом W3, добовий суд договорів — W2 (DOC-T.131).
    ClusterHealthCheckWorker.perform_async(date_string)
  end
end
