# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class DailyAggregationWorker
  include Sidekiq::Job

  # Пріоритет "low". Дедуплікації на рівні черги немає (⚖️ 2026-12-17, ARCH.59 — Sidekiq
  # Pro/Ent не купуємо): ПОСЛІДОВНИЙ повторний прохід переписує ту саму добу — вона їде аргументом
  # джоби. Паралельного спиняє унікальний індекс — `InsightGeneratorService#process_cluster_batch`.
  sidekiq_options queue: "low", retry: 3

  # Скільки діб перед звітною тік перевіряє на пропуск. sidekiq-scheduler пропущеного тіку не повторює:
  # о 01:00 лежав Redis чи машина — і доба лишалась без інсайтів, доки її не помітить людина.
  CATCH_UP_DAYS = 7

  def perform(date_string = nil)
    # 1. ВИЗНАЧЕННЯ ЦІЛЬОВОЇ ДАТИ (The Project Pulse)
    # [ARCH.100] Якір доби — з One-Home `AiInsight.reporting_date`, і рахує його лише ТІК: він аргументу не несе, тож
    # першим ділом, ще до бази, ставить себе ж із явною добою. Доти добу рахував кожен повтор наново, і Retry з
    # DeadSet після півночі UTC звітував успіх за іншу добу, а доба збою лишалась порожньою.
    if date_string.blank?
      self.class.perform_async(AiInsight.reporting_date.to_s)
      return
    end

    target_date = Date.parse(date_string)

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

    # Лише з доби звіту: перепрогін давньої доби (руками чи з DeadSet) не запускає інших.
    enqueue_missed_days(target_date) if target_date == AiInsight.reporting_date

  rescue Date::Error => e
    # ⚠️ Рядок доти казав «Невірний формат дати: #{date_string}» і робив
    # мовчазне припущення: деталь винятку не біндилась узагалі, тож
    # причина парс-збою гинула.
    Rails.logger.error "🛑 [Хронометрист] Невірний формат дати (аргумент: #{date_string.inspect}): #{e.message}"
  rescue StandardError => e
    # Ми не використовуємо raise тут, якщо не хочемо, щоб Sidekiq нескінченно
    # намагався перерахувати день, який "зламався" (залежить від політики ретраїв).
    # Але для критичних збоїв — raise необхідний.
    Rails.logger.error "🛑 [Хронометрист] Критичний збій циклу агрегації: #{e.message}"
    raise e
  end

  private

  # Доба без кластерного інсайту — пропущена або темна; яка з двох, розсудить її власна джоба (є телеметрія чи ні).
  # Кластерний рядок, а не деревний: їх на добу стільки, скільки кластерів. ⚠️ Стелі: добу, з якої доїхала лише
  # частина чанків, це вважає зробленою (решта — у DeadSet), а темну перепитує щоночі, доки вона у вікні.
  def enqueue_missed_days(reporting_date)
    days = ((reporting_date - CATCH_UP_DAYS)...reporting_date).to_a
    done = AiInsight.where(analyzable_type: "Cluster", insight_type: :daily_health_summary, target_date: days)
                    .distinct.pluck(:target_date)

    (days - done).each { |day| self.class.perform_async(day.to_s) }
  rescue StandardError => e
    # 🔴 Оркестратор звітної доби вже в черзі: виняток звідси повторив би джобу разом із ним, і два проходи однієї доби
    # пішли б паралельно. Повтору й не треба — наступний тік питає те саме вікно.
    Rails.logger.error "🛑 [Хронометрист] Добір пропущених діб не вдався (#{e.class}: #{e.message}) — перепитає наступний тік."
    SilkenNet::SentryReport.capture(e)
  end
end
