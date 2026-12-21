# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class DailyAggregationWorker
  include Sidekiq::Job

  # Пріоритет "low". Дедуплікації на рівні черги немає (⚖️ 2026-12-17, ARCH.59 — Sidekiq
  # Pro/Ent не купуємо): повторний прохід переписує ту саму добу — її якорить
  # `AiInsight.reporting_date` (ARCH.100), а звіт тримає унікальний індекс `ai_insights`.
  sidekiq_options queue: "low", retry: 3

  def perform(date_string = nil)
    # 1. ВИЗНАЧЕННЯ ЦІЛЬОВОЇ ДАТИ (The Project Pulse)
    # [ARCH.100] Якір доби — з One-Home `AiInsight.reporting_date`: цей воркер ПИШЕ добу,
    # якою потім читають перерахунок здоровʼя кластера й показ, тож розходження тут коштує найдорожче.
    target_date = date_string.present? ? Date.parse(date_string) : AiInsight.reporting_date

    Rails.logger.info "🕒 [Хронометрист] Початок великої агрегації за #{target_date}..."

    # [A-3: Wiki 04_02 §11 — покластерна обробка чанками]
    # Замість синхронного InsightGeneratorService.call (OOM-ризик при 10M+ дерев)
    # запускаємо оркестратор чанків. Кожен чанк після своїх інсайтів перераховує здоровʼя
    # своїх кластерів (GenerateClusterInsightWorker); cron 02:00 UTC (ClusterHealthCheckWorker) — запасний.
    #
    # Перевіряємо наявність телеметрії перед запуском оркестратора.
    # EDGE CASE: якщо телеметрія існує, але всі дерева неактивні —
    # оркестратор побачить порожній cluster_baselines і поверне nil, не поставивши чанків.
    has_telemetry = TelemetryLog.where(created_at: target_date.beginning_of_day..target_date.end_of_day).exists?

    if has_telemetry
      InsightGeneratorOrchestratorWorker.perform_async(target_date.to_s)

      Rails.logger.info "✅ [Хронометрист] Дані є за #{target_date}. Батч-агрегацію запущено."
    else
      Rails.logger.warn "⚠️ [Хронометрист] За #{target_date} не знайдено даних для агрегації. Ланцюг аудиту зупинено."
      # ⊕ [ARCH.123] Повістку `global_blackout` знято (⚖️ founder 2026-12-20, «П4 — договір
      # NaaS» Р2, `01_03 §4`): машинного резолвера в неї не було, тож вона глушила тишу
      # дерев кластера, доки її не закриє людина, — глушник, що переживав власну причину.
      # Темний кластер глушить пара Королеви (`queen_offline`/`queen_uplink_lost`), а
      # алерти тиші дерев приходять раніше за цей крон (sweeper кожні 5 хв, поріг 24 год).
    end

  rescue Date::Error => e
    # ⚠️ Рядок доти казав «Невірний формат дати: #{date_string}» і робив ДВА
    # мовчазні припущення. Перше: деталь винятку не біндилась узагалі, тож
    # причина парс-збою гинула. Друге, гірше: провина приписувалась `date_string`,
    # а cron кличе воркер БЕЗ аргументу (`config/sidekiq.yml`) — тоді він `nil`,
    # лог друкує порожнечу, і читач шукає дефект у вході, якого не було.
    Rails.logger.error "🛑 [Хронометрист] Невірний формат дати (аргумент: #{date_string.inspect}): #{e.message}"
  rescue StandardError => e
    # Ми не використовуємо raise тут, якщо не хочемо, щоб Sidekiq нескінченно
    # намагався перерахувати день, який "зламався" (залежить від політики ретраїв).
    # Але для критичних збоїв — raise необхідний.
    Rails.logger.error "🛑 [Хронометрист] Критичний збій циклу агрегації: #{e.message}"
    raise e
  end
end
