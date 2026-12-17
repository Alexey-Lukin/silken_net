# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# = ===================================================================
# 🌳 GENERATE CLUSTER INSIGHT WORKER (чанк InsightGeneratorOrchestratorWorker)
# = ===================================================================
# [A-3: Wiki 04_02 §11 — покластерна обробка чанками]
#
# Обробляє чанк кластерів, поставлений InsightGeneratorOrchestratorWorker.
# Кожен інстанс отримує масив cluster_ids (до CLUSTER_BATCH_SIZE елементів)
# та створює tree-level і cluster-level AiInsight для кожного кластера.
#
# [МАСШТАБ]: При 10M–1B дерев доба дає тисячі таких воркерів; спільного кроку
# «після всіх чанків» немає (⚖️ 2026-12-17, ARCH.59 — Sidekiq Pro не купуємо), тож здоровʼя
# своїх кластерів кожен чанк перераховує сам (`recalculate_cluster_health!` нижче).
class GenerateClusterInsightWorker
  include Sidekiq::Job

  # Та сама черга, що й InsightGeneratorOrchestratorWorker.
  sidekiq_options queue: "low", retry: 3

  # @param cluster_ids [Array<Integer>] масив ID кластерів для обробки
  # @param date_string [String] ISO8601 дата для агрегації
  def perform(cluster_ids, date_string)
    date = Date.parse(date_string)
    stats = { processed: 0, clusters: 0, errors: 0 }

    service = InsightGeneratorService.new(date)
    processed = service.process_cluster_batch(cluster_ids)
    recalculate_cluster_health!(cluster_ids, date)

    stats[:processed] = processed
    stats[:clusters] = cluster_ids.size

    Rails.logger.info "📊 [Insight Batch] Чанк #{date}: оброблено #{stats[:processed]} вузлів " \
                      "у #{stats[:clusters]} кластерах."
  rescue StandardError => e
    Rails.logger.error "🛑 [Insight Batch] Помилка чанку #{date}: #{e.message}"
    raise e
  end

  private

  # [ARCH.59 лік 1] Здоровʼя кластера — ПІСЛЯ його інсайту доби. Колбек батча, що мав це давати,
  # не виконувався ніколи (Sidekiq Pro не купуємо, ⚖️ 2026-12-17), а cron 02:00
  # (`ClusterHealthCheckWorker`) у повільну ніч — черга `low` дренажиться останньою — біг раніше
  # за чанк і писав `nil`; для `health_index` він лишається запасним. Лише за добу звіту:
  # `health_index` — одна кешована колонка «за `AiInsight.reporting_date`» (`04_01`), тож
  # перепрогін давньої доби не сміє її переписати [ARCH.100]. Прилад не валить прохід: збій
  # перерахунку лише логується — інакше ретрай чанка переписав би всі його інсайти заради
  # кешованого числа, яке cron однаково перерахує.
  def recalculate_cluster_health!(cluster_ids, date)
    return unless date == AiInsight.reporting_date

    Cluster.where(id: cluster_ids).find_each do |cluster|
      cluster.recalculate_health_index!(date)
    rescue StandardError => e
      Rails.logger.warn "⚠️ [Insight Batch] Перерахунок здоровʼя кластера ##{cluster.id} за #{date} не вдався: #{e.message}"
    end
  end
end
