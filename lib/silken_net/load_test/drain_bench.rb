# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "base64"

module SilkenNet
  module LoadTest
    # = ===================================================================
    # 🕳️ DrainBench — Sidekiq drain-throughput пайплайну (INF.23)
    # = ===================================================================
    # Міряє СПРАВЖНЮ стелю (load-model: не UDP-intake, а дренаж батчів). Два
    # режими з РІЗНИМИ питаннями (red-team #3):
    #
    #   • backlog — насипати K батчів, зміряти time-to-drain → μ (max backlog
    #     throughput). Відповідає INF.23 «drain-rate під backlog». ⚠️ μ ≠
    #     sustainable λ; латентність тут = queue-wait ≈ K/μ, НЕ сервіс.
    #   • arrival — подавати батчі темпом λ, дивитись чи backlog стабільний
    #     (drain встигає) чи росте необмежено (λ > μ). Відповідає SLO-питанню
    #     06_08 §2.4 (completion під arrival), а не μ.
    #
    # ⚠️ Обидва режими РЕАЛЬНО дренажать → потрібен ЖИВИЙ Sidekiq-процес
    # (bin/coap_load проти dev/staging-стека).
    # 🔑 Кінець прогону — останній рядок `TelemetryLog`, який він поклав у базу. ⛔ Не лічильники
    # Sidekiq: «зайнятих» він оновлює раз на 10 с, а retry/scheduled у нього спільні на весь Redis,
    # тож за ними кінець ловиться під ще живими воркерами, із запізненням або ніколи. Рядка досить:
    # кадр гарнеса — гомеостаз, і далі по чергах він не ставить нічого (носій — спека).
    # Годинник один, `Time.current`: ним job-процес штампує `created_at`, а на слоті обидва процеси
    # на одному хості.
    # ⛔ DB-пулів звіт не несе [INF.23, 2026-12-24]: дренажить ІНШИЙ процес, тож гарнес бачив би
    # власний порожній пул. Пули всіх трьох Postgres-DB (drain-cost TOP-1: primary + Solid
    # Cache + Solid Cable — «Rails.cache»/broadcast НЕ Redis) каже job-процес: `silkennet_db_pool_*`.
    class DrainBench
      POLL_S = 0.5
      # Спокійний кадр: у межах розпакувальника (`SAFE_*_RANGE`), тривоги не будить.
      READING = { metabolism_s: 3600, voltage_mv: 3300, temperature_c: 20 }.freeze
      # Стільки без жодного нового рядка — і прогін закінчено, хай лягло й не все; батч триває секунди.
      QUIET_S = 60

      class << self
        # BACKLOG-режим → μ. Батчі зібрано ДО годинника, а він іде ДО постановки: воркери дренажать
        # увесь час, поки черга ще росте.
        def run_backlog(result, batches:, batch_size: 45)
          jobs       = batch_jobs(result, batches, batch_size)
          expected   = batches * [ batch_size, result.trees.size ].min
          started_at = Time.current
          UnpackTelemetryWorker.perform_bulk(jobs, batch_size: 100)
          landed, finished_at = wait_for_rows(result, since: started_at, expected: expected)

          wall = finished_at - started_at
          {
            mode: :backlog, jobs: batches, wall_s: wall.round(3),
            throughput_jobs_s: (batches * landed.fdiv(expected) / wall).round(1),
            rows_landed: landed, rows_expected: expected,
            caveat: "μ = max-backlog throughput; НЕ sustainable λ. Латентність = queue-wait."
          }
        end

        # ARRIVAL-режим → sustainable λ. Подавати `batches` темпом λ батчів/с,
        # дивитись чи backlog розходиться. Повертає backlog-траєкторію (глибина
        # uplink у часі) — монотонне зростання = λ пробив μ. ⚠️ Вердикт — про
        # `achieved_lambda`: коли постановка повільніша за запитаний темп,
        # впирається гарнес, а не дренаж. Latency-перцентилі
        # [target: потребує per-job enqueued_at→processed middleware — 00_07].
        def run_arrival(result, batches:, lambda_per_s:, batch_size: 45)
          raise ArgumentError, "lambda_per_s має бути > 0" unless lambda_per_s.positive?

          jobs       = batch_jobs(result, batches, batch_size)
          expected   = batches * [ batch_size, result.trees.size ].min
          interval   = 1.0 / lambda_per_s
          depths     = []
          started_at = pushed_at = Time.current
          jobs.each.with_index(1) do |job, sent|
            pushed_at = Time.current
            UnpackTelemetryWorker.perform_async(*job)
            depths << Sidekiq::Queue.new("uplink").size
            # Пауза — до запланованої миті наступної подачі, а не повний інтервал поверх постановки.
            slack = started_at + (sent * interval) - Time.current
            sleep(slack) if slack.positive?
          end
          achieved = batches / (Time.current - started_at)
          landed, finished_at = wait_for_rows(result, since: started_at, expected: expected)
          {
            mode: :arrival, lambda_per_s: lambda_per_s, achieved_lambda: achieved.round(2), batches: batches,
            backlog_trajectory: depths, backlog_diverged: diverging?(depths),
            # Лягло не все — хвоста немає: останній рядок міг лягти ще до останньої подачі.
            drain_tail_s: ((finished_at - pushed_at).round(3) if landed >= expected),
            rows_landed: landed, rows_expected: expected
          }
        end

        private

        # Джоби з готовими батчами provisioned Королеви. Кадри складає двійник вузла: дерева повторюються між
        # батчами, тож номер у кожного свій, а EMA гріється, як у справжнього.
        def batch_jobs(result, batches, batch_size)
          raise "TELEMETRY_CCM_ENABLED не увімкнено: сервер різав би батч CCM-кадрів по 21 байту" unless TelemetryUnpackerService.ccm_enabled?

          gateway = result.gateway
          key     = gateway.hardware_key.coap_binary_key
          soldier = Hil::SoldierNode.new
          Array.new(batches) do
            airs = result.trees.sample(batch_size).map { |tree| soldier.transmit(tree, **READING).air }
            [ Base64.strict_encode64(TelemetryBatchFactory.encrypted_batch(key: key, airs: airs)), gateway.ip_address, gateway.uid ]
          end
        end

        # Скільки рядків прогону лягло й коли ліг останній: мить кінця — його мітка, а не наше
        # опитування. Нестачу звіт друкує сам (`rows_landed` проти `rows_expected`).
        def wait_for_rows(result, since:, expected:)
          rows = ::TelemetryLog.where(tree_id: result.trees.map(&:id), created_at: since..)
          ::TelemetryLog.uncached do # з `rails runner` опитування інакше читало б кеш запитів, тобто перший нуль
            landed = rows.count
            quiet  = 0
            while landed < expected && quiet < QUIET_S
              sleep POLL_S
              count  = rows.count
              quiet  = count > landed ? 0 : quiet + POLL_S
              landed = count
            end
            raise "за #{QUIET_S} с не ліг жоден рядок — чи живий Sidekiq-процес на черзі uplink?" if landed.zero?

            [ landed, rows.maximum(:created_at) ]
          end
        end

        # Черга росте: остання третина глибша за першу й жодного разу не спорожніла — справжнє
        # розходження до порожньої черги вже не вертається. Без другої умови прогін, що стартував
        # порожнім, бракувала б перша-ліпша ненульова глибина наприкінці.
        def diverging?(depths)
          return false if depths.size < 6

          first, last = depths.first(depths.size / 3), depths.last(depths.size / 3)
          last.min.positive? && last.sum > first.sum * 1.5
        end
      end
    end
  end
end
