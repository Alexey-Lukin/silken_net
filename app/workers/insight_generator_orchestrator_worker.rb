# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# = ===================================================================
# 🧠 INSIGHT GENERATOR ORCHESTRATOR
# = ===================================================================
# [A-3: Wiki 04_02 §11 — покластерна обробка чанками]
#
# При 10M+ дерев монолітний InsightGeneratorService#perform є OOM-ризиком.
# Цей оркестратор розбиває обробку на GenerateClusterInsightWorker чанки.
#
# Кроку «після ВСІХ чанків» немає (⚖️ 2026-12-17, ARCH.59 — Sidekiq Pro з його `Batch`
# не купуємо): здоровʼя своїх кластерів перераховує кінець кожного чанка
# (`GenerateClusterInsightWorker`, ARCH.59 лік 1), cron 02:00 UTC (`ClusterHealthCheckWorker`) — запасний.
#
# Використання (з DailyAggregationWorker):
#   InsightGeneratorOrchestratorWorker.perform_async(target_date.to_s)
class InsightGeneratorOrchestratorWorker
  include Sidekiq::Job

  # Дедуплікації на рівні черги немає (⚖️ 2026-12-17, ARCH.59 — Sidekiq Pro/Ent не
  # купуємо): запис іде за ключем `AiInsight.reporting_date` (One-Home доби, ARCH.100),
  # тож ПОСЛІДОВНИЙ повторний прохід переписує ту саму добу, а не створює другу
  # (паралельний — стеля `InsightGeneratorService#process_cluster_batch`).
  sidekiq_options queue: "low", retry: 3

  # [МАСШТАБ]: Кількість кластерів в одному GenerateClusterInsightWorker.
  # При 100K кластерів = 1000 чанків. Оптимальний розмір: достатньо великий
  # для ефективності БД, достатньо малий для паралелізму Sidekiq.
  CLUSTER_BATCH_SIZE = 100

  def perform(date_string = nil)
    target_date = date_string.present? ? Date.parse(date_string) : AiInsight.reporting_date

    Rails.logger.info "🧠 [Insight Orchestrator] Початок батч-агрегації за #{target_date}..."

    # 1. Визначаємо кластери з даними (один легкий SQL-запит)
    service = InsightGeneratorService.new(target_date)
    baselines = service.cluster_baselines
    cluster_ids = baselines.keys

    # [ARCH.84] Дерева поза обробленими кластерами дістають явний `nil` — і саме
    # ТУТ, бо шардовані воркери бачать лише свій чанк і про мовчазний кластер не
    # дізнаються ніколи. Дім правила один — `InsightGeneratorService`; це другий
    # його викликач, не друга копія. Лише за добу звіту — підстава там же, `#reporting_day?`.
    InsightGeneratorService.reset_stress_outside(cluster_ids) if service.reporting_day?

    if cluster_ids.empty?
      Rails.logger.warn "⚠️ [Insight Orchestrator] За #{target_date} немає кластерів з даними."
      return
    end

    # 2. Ідемпотентність забезпечується на рівні кожного GenerateClusterInsightWorker:
    # кожен child-воркер видаляє старі інсайти ТІЛЬКИ для своїх кластерів перед створенням нових.
    # Глобальний delete_all тут НЕ потрібен і створює race condition:
    # паралельні воркери можуть вставити інсайти після глобального delete, а інший воркер
    # знову зробить per-cluster delete, видаливши вже створені дані.

    # 3. Ставимо чанки в чергу
    chunks = cluster_ids.each_slice(CLUSTER_BATCH_SIZE).to_a
    chunks.each { |chunk| GenerateClusterInsightWorker.perform_async(chunk, target_date.to_s) }

    Rails.logger.info "📦 [Insight Orchestrator] #{chunks.size} чанків по #{CLUSTER_BATCH_SIZE} " \
                      "кластерів (#{cluster_ids.size} всього) за #{target_date} поставлено в чергу."
  end
end
