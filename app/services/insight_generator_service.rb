# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class InsightGeneratorService < ApplicationService
  def initialize(date = AiInsight.reporting_date)
    @date = date
    @start_time = date.beginning_of_day
    @end_time = date.end_of_day
    @processed_count = 0
    @reporting_day = date == AiInsight.reporting_date
  end

  # [ARCH.100] `trees.latest_stress_index` — ОДНА колонка «стрес за добу звіту», як `clusters.health_index`
  # (той самий гард — `GenerateClusterInsightWorker#recalculate_cluster_health!`). Перепрогін давньої доби —
  # Retry з DeadSet чи наздоганяння пропущеного тіку — пише інсайти тієї доби, а колонки не рухає: інакше
  # маркер на мапі відкочувався б на позаминулу добу. Один раз на прохід, щоб північ посередині його не розколола.
  def reporting_day? = @reporting_day

  # Синхронний режим: обробляє ВСІ кластери в одному процесі.
  # Підходить для малих датасетів або прямого виклику через InsightGeneratorService.call(date).
  # Для масштабу 10M+ дерев використовуйте InsightGeneratorOrchestratorWorker (чанки).
  # 🔴 [ARCH.84] Вердикт за добу мусить дістати КОЖНЕ дерево, а обидва шляхи
  # писача обходять лише кластери з даними (`cluster_baselines.keys`) — тож
  # повністю мовчазний кластер не відвідується взагалі, і його дерева тримали б
  # учорашній стрес: «постаріла підміна виміру», яку `Cluster#recalculate_health_index!`
  # (`04_01 §3`) називає небезпечнішою за очевидну, бо вона правдоподібна.
  #
  # Один set-based UPDATE, а не обхід флоту: межа `IS NOT NULL` лишає в наборі
  # тільки рядки, які справді треба занулити (10¹²-масштаб — `00_01 §1.1`).
  # ⚠️ `cluster_id IS NULL` враховано ЯВНО: `belongs_to :cluster, optional: true`,
  # а `NOT IN` такі рядки мовчки виключає — та сама сліпота, що [ARCH.98].
  # 🔴 [ARCH.84] `update_all` колбеків не пускає, тож маркери цих дерев лишались
  # би з учорашнім кольором на відкритому дашборді — і глядач не відрізнив би
  # «ще не виміряли» від «броадкаст зламався», тобто фікс чесного кольору не
  # доїжджав би саме там, де мав.
  #
  # ⚠️ Множину для броадкасту звужено ДВІЧІ, і обидва звуження принципові:
  # (а) `where.not(latest_stress_index: nil)` уже стоїть — оновлюємо лише те,
  #     що справді змінюється; (б) `geolocated` — дерево без координат маркера
  #     не має взагалі (`broadcast_map_update` сам це гейтує), тож вантажити його
  #     означало б платити за вузол, якого на мапі немає.
  # ⛔ І НЕ `tree.reload` перед броадкастом: `update_all` щойно поставив рівно
  # одну колонку у відоме значення, тож перечитувати рядок означало б додати по
  # SELECT-у на дерево — N+1 рівно на тому шляху, заради ефективності якого
  # set-based `UPDATE` тут і стоїть. Синхронізуємо в памʼяті.
  # Ціна: один SELECT id-шок на добовий прогін.
  def self.reset_stress_outside(cluster_ids)
    base = Tree.where.not(latest_stress_index: nil)
    scope = if cluster_ids.blank?
              base
    else
              base.where.not(cluster_id: cluster_ids).or(base.where(cluster_id: nil))
    end

    remapped = scope.geolocated.includes(:unresolved_ews_alerts, cluster: :organization).to_a
    affected = scope.update_all(latest_stress_index: nil)
    remapped.each do |tree|
      tree.latest_stress_index = nil
      tree.broadcast_map_update
    end
    affected
  end

  def perform
    Rails.logger.info "🧠 [Insight Generator] Початок масової агрегації за #{@date}..."

    # ⚡ [ОПТИМІЗАЦІЯ N+1]: Завантажуємо Базлайни ВСІХ кластерів одним запитом перед циклом.
    # Це прибирає сотні важких JOIN запитів усередині Cluster.find_each.
    @baselines_map = prefetch_cluster_baselines

    # 2. ПОКЛАСТЕРНА ОБРОБКА З AI-GUARD
    # [ОПТИМІЗАЦІЯ]: Обробляємо тільки кластери з даними замість Cluster.find_each
    processed_cluster_ids = @baselines_map.keys

    # [P1 FIX DATA-LOSS]: Транзакційний swap — якщо процес впаде під час регенерації,
    # транзакція відкочується і старі інсайти залишаються неушкодженими.
    ActiveRecord::Base.transaction do
      # 1. ІДЕМПОТЕНТНІСТЬ: Очищуємо старі інсайти за цю дату перед перерахунком
      AiInsight.where(target_date: @date, insight_type: :daily_health_summary).delete_all

      # [ARCH.84] Дерева поза обробленими кластерами — теж вердикт за цю добу.
      self.class.reset_stress_outside(processed_cluster_ids) if reporting_day?

      unless processed_cluster_ids.empty?
        Cluster.where(id: processed_cluster_ids).find_each do |cluster|
          process_cluster_trees(cluster, @baselines_map[cluster.id])
        end

        # 3. АГРЕГАЦІЯ КЛАСТЕРІВ — тільки для кластерів з даними (без повторної ітерації)
        aggregate_clusters!(processed_cluster_ids)
      end
    end

    Rails.logger.info "✅ [Insight Generator] Цикл завершено. Оброблено вузлів: #{@processed_count}"
    { processed_count: @processed_count, date: @date }
  end

  # =========================================================================
  # PUBLIC API ДЛЯ ЧАНКОВОГО РЕЖИМУ (InsightGeneratorOrchestratorWorker)
  # =========================================================================
  # Використовується GenerateClusterInsightWorker для обробки чанку кластерів.
  # Кожен воркер отримує масив cluster_ids та обробляє їх незалежно.

  # Повертає Hash { cluster_id => { temp:, z: } } для кластерів, що мають дані.
  # Якщо cluster_ids передано — фільтрує тільки вказані кластери.
  def cluster_baselines(cluster_ids = nil)
    prefetch_cluster_baselines(cluster_ids)
  end

  # Обробляє чанк кластерів: створює tree-level та cluster-level AiInsight.
  # Ідемпотентний: видаляє старі інсайти для вказаних кластерів перед перерахунком.
  # Видалення й запис ідуть без транзакції й замка, тож два паралельні проходи однієї доби зносять рядки одне одного;
  # другого рядка того самого дерева не пускає база (`idx_ai_insights_unique_report` бачить і порожнє джерело),
  # відмова валить чанк, і повтор переписує добу начисто [ARCH.59].
  # @param cluster_ids [Array<Integer>] масив ID кластерів для обробки
  # @return [Integer] кількість оброблених вузлів
  def process_cluster_batch(cluster_ids)
    baselines = prefetch_cluster_baselines(cluster_ids)

    Cluster.where(id: cluster_ids).find_each do |cluster|
      cluster_baseline = baselines[cluster.id]
      next unless cluster_baseline

      # Ідемпотентність: очищуємо старі інсайти для дерев ТА кластера
      tree_ids = cluster.trees.select(:id)
      AiInsight.where(analyzable_type: "Tree", analyzable_id: tree_ids,
                      insight_type: :daily_health_summary, target_date: @date).delete_all
      AiInsight.where(analyzable_type: "Cluster", analyzable_id: cluster.id,
                      insight_type: :daily_health_summary, target_date: @date).delete_all

      process_cluster_trees(cluster, cluster_baseline)
      aggregate_cluster!(cluster)
    end

    @processed_count
  end

  # ⛔ [ARCH.59, ⚖️ 2026-08-21] DELETE-шляху над `telemetry_logs` тут БІЛЬШЕ НЕМАЄ, і це
  # присуд, а не прибирання мертвого коду. Стояв `cleanup_old_logs!` — `delete_all`
  # батчами по рядках, старших 7 днів, з єдиним гардом на `oracle_status`.
  #
  # Ретеншн сирої телеметрії робить ВИКЛЮЧНО дроп місячних партицій, і причина не
  # смакова: тракт архіву вже ОЧІКУЄ саме цієї події й має для неї чесний стан
  # (`TelemetryArchiveBatch.retention_expired` = «листя менше, бо партиції дропнуто —
  # НЕ tamper»). Другий механізм зникнення рядків зробив би той статус неоднозначним,
  # тобто зіпсував би єдиний прилад, яким ми відрізняємо ретеншн від підміни.
  #
  # ⚠️ Дві ціни семиденного вікна, виміряні окремо й обидві поза цим файлом:
  # `Mrv::LineageReportService` гілки «джерельні рядки застаріли» не має й досі:
  # після [ARCH.70] дроп дасть `subroot_diverged`, тобто НАСЛІДОК без причини.
  # ⚠️ Аргумент від 08-21 звучав сильніше («видав би ЧУЖИЙ діагноз — дерево
  # змінило кластер») і цю силу втратив; чинне слабше: тракт не відрізняє нашу
  # ретеншн-дію від підміни payload'а, і саме тому другий механізм зникнення
  # рядків лишається забороненим;
  # а пін архівного батча їде чергою `low`, тож видалення встигало б випередити його —
  # і `archiveRoot`, уже записаний on-chain, лишався б без офчейн-свідка.
  # ⊕ [DOC-T.131 · W5, 2026-11-30] Дві ноги з трьох упали: писача `retention_expired` і пін
  # архів-батча (пін-воркер) знято зрізом W5, тож «єдиний прилад» вище більше нічого не міряє;
  # саму модель `TelemetryArchiveBatch` і колонку `oracle_status` знято зрізом W1 (DOC-T.131).
  # Заборону тримає нога lineage-бандла (`subroot_diverged` — наслідок без причини), слабша, але чинна.
  # Механізм дропу — `00_07` ARCH.70; носій цієї заборони — `spec/quality/telemetry_retention_home_spec.rb`.

  private

  # ⚡ [ANTI-N+1]: Агрегація базлайнів одним GROUP BY.
  # Якщо cluster_ids передано — фільтрує тільки вказані кластери.
  def prefetch_cluster_baselines(cluster_ids = nil)
    scope = TelemetryLog.joins(:tree)
                        .where(created_at: @start_time..@end_time)
    scope = scope.where(trees: { cluster_id: cluster_ids }) if cluster_ids

    scope.group("trees.cluster_id")
         .select(
           "trees.cluster_id",
           "AVG(temperature_c) as avg_temp",
           "AVG(z_value) as avg_z"
         ).each_with_object({}) do |row, hash|
           hash[row.cluster_id] = {
             temp: row.avg_temp.to_f,
             z: row.avg_z&.to_f
           }
         end
  end

  # ⚡ [ANTI-N+1]: Агрегація статистики для всіх дерев кластера одним GROUP BY
  def prefetch_tree_stats(cluster)
    TelemetryLog.where(tree_id: cluster.trees.select(:id))
                .where(created_at: @start_time..@end_time)
                .group(:tree_id)
                .select(
                  "tree_id",
                  "AVG(temperature_c) as avg_temp",
                  "MAX(temperature_c) as max_temp",
                  "AVG(voltage_mv) as avg_vcap",
                  "AVG(z_value) as avg_z",
                  "AVG(vpd) as avg_vpd",
                  "MAX(acoustic_events) as max_acoustic",
                  "SUM(growth_points) as total_growth",
                  "MAX(bio_status) as max_status",
                  # [FW.50 · ARCH.102] Доба ВИМІРЯНА, якщо є хоч один не-panic рядок: panic
                  # сенсорів не несе, а температура вже не свідок виміру — CCM-кадр із
                  # сентинелом пише її NULL при живих решті полях.
                  "COUNT(*) FILTER (WHERE NOT panic) as measured_rows"
                ).each_with_object({}) do |row, hash|
                  hash[row.tree_id] = row
                end
  end

  # ⚡ [ANTI-N+1]: Агрегуємо статистику для ВСІХ дерев кластера одним SQL-запитом,
  # потім ітеруємо дерева й генеруємо tree-level інсайти. Спільний хот-патч для
  # синхронного #perform та батчевого #process_cluster_batch (DRY).
  def process_cluster_trees(cluster, cluster_baseline)
    tree_stats_map = prefetch_tree_stats(cluster)

    cluster.trees.includes(:unresolved_ews_alerts).find_each do |tree|
      stats = tree_stats_map[tree.id]

      # 🔴 [ARCH.84] Дерево без телеметрії за добу дістає ЯВНИЙ `nil`, а не пропуск.
      # Доти тут стояв `next unless stats` — і денормалізований стрес лишався
      # стояти з попереднього прогону НАЗАВЖДИ: понеділковий 0.42 на вівторковій
      # темряві. Це підміна виміру, лише постаріла, і тим небезпечніша, що
      # правдоподібна — дослівно те, чого уникає дзеркальний
      # `Cluster#recalculate_health_index!` (`04_01 §3`), і чого ця колонка не
      # уникала. Ціна нульова за скануванням: цикл уже обходить КОЖНЕ дерево
      # кластера, `prefetch_tree_stats` — один згрупований запит; додається
      # лише запис, і лише для мовчазної меншості (поріг тиші — 24 год).
      # [ARCH.102] Доба, де лежать лише panic-рядки, ВИМІРУ теж не має — вона падає в ту
      # саму гілку, а не лишає вчорашній стрес. ⚠️ [FW.50] Гейт — лічильник не-panic рядків,
      # НЕ `avg_temp`: доба, де застряг лише температурний канал, виміряна (кадр живий), і
      # прочитана тишею вона випала б зі знаменника свідків, тоді як бали за ті самі
      # кадри нараховано.
      unless measured_day?(stats)
        # [ARCH.84] `update_column` колбеків не пускає, тож броадкаст явний —
        # інакше маркер лишався б учорашнім кольором до перезавантаження.
        # Гард `unless nil?` уже означає «значення змінилось», тож зайвих не буде.
        if reporting_day? && !tree.latest_stress_index.nil?
          tree.update_column(:latest_stress_index, nil)
          tree.broadcast_map_update
        end
        next
      end

      @processed_count += 1 if generate_for_tree(tree, cluster_baseline, stats)
    end
  end

  def generate_for_tree(tree, baseline, stats)
    return false unless measured_day?(stats)

    # 🛡️ [AI FRAUD GUARD]: Перевірка на "занадто ідеальні" показники — ІНЕРТНА свідомо
    # (другої виміряної осі немає, див. #detect_fraud?)
    is_fraud = detect_fraud?(stats, baseline)

    # Якщо виявлено фрод - ми блокуємо ріст і максимізуємо стрес
    final_growth = is_fraud ? 0 : stats.total_growth.to_i

    # Фрод тримає стрес на 1.0; інакше — лише прямі сигнали, а без них `nil` [E.64 (Б)].
    stress_index = is_fraud ? 1.0 : calculate_stress_index(stats)

    # [VPD weather-confounder, 05_05 §7] Discount-only weather gate so a humid
    # spell cannot inflate a cluster's stress. STRUCTURALLY inert —
    # see #apply_weather_confounder.
    # ⚠️ Друга умова гейта — пряме відхилення стану дерева — виміру не має:
    # `delta_t` (`metabolism_s`) міряє стан комірки, не дерево (01_03 §4), тож
    # дисконт не спрацює й після VPD-калібрування; тригер — прямий вимір (04_02 §VPD).
    unless is_fraud
      stress_index = apply_weather_confounder(stress_index, stats.avg_vpd&.to_f)
    end

    summary = is_fraud ? "🚨 КРИТИЧНО: Виявлено фрод-телеметрію (аномальне відхилення від кластера)." : generate_summary(stats.max_status.to_i, stats.avg_temp&.to_f, stats.avg_z)

    AiInsight.create!(
      analyzable: tree,
      insight_type: :daily_health_summary,
      target_date: @date,
      # NULL, коли температуру за добу не виміряно (FW.50) — не 0.0 °C (backend #64).
      average_temperature: stats.avg_temp&.to_f&.round(2),
      stress_index: stress_index,
      total_growth_points: final_growth,
      summary: summary,
      fraud_detected: is_fraud,
      reasoning: {
        # [FW.66 (Б)] CCM-рядок z не має (Лоренца в CCM-ері немає), тож доба лише з
        # CCM-рядків дає NULL, а `.to_f` зробив би з нього виміряний нуль, який хроніка
        # друкує замість «немає даних» (backend #64).
        avg_z: stats.avg_z&.to_f&.round(4),
        # [FW.66 · wire-rev2.2] CCM-рядок акустики не везе (NULL) — `.to_i` зробив би з нього
        # виміряний нуль, той самий клас, що `avg_z` рядком нижче (backend #64).
        max_acoustic: stats.max_acoustic&.to_i,
        max_temp: stats.max_temp&.to_f&.round(1),
        avg_vcap: stats.avg_vcap&.to_i,
        avg_vpd: stats.avg_vpd&.to_f&.round(3) # nil доки firmware не шле VPD (HW.32)
      }
    )

    # [ВИПРАВЛЕНО: N+1 TreeBlueprint#current_stress]:
    # Денормалізуємо stress_index прямо в таблицю trees (аналогічно latest_voltage_mv).
    # Це усуває N+1 запит для кожного дерева при серіалізації (TreeBlueprint, MapNode).
    # Використовуємо update_column для швидкодії без callbacks (hot path для мільйонів дерев).
    # 🔴 [ARCH.84] І саме тому броадкаст мапи тут ЯВНИЙ: `update_column` не пускає
    # `after_update_commit`, тож чесний колір стресу не доїжджав до відкритого
    # дашборда ЖОДНОГО разу. Фаєримо лише на РЕАЛЬНІЙ зміні — прогін щоденний, а
    # дерево, чий стрес не зрушив, перемальовувати нема за чим.
    if reporting_day?
      stress_changed = tree.latest_stress_index != stress_index
      tree.update_column(:latest_stress_index, stress_index)
      tree.broadcast_map_update if stress_changed
    end

    # ⚡ [ВИПРАВЛЕНО]:
    # Ми більше не "вбиваємо" дерево миттєво. Створюємо критичну тривогу для перевірки.
    # Помилка ШІ не сміє списати живе дерево: вирок виносить людина.
    if is_fraud
      AlertDispatchService.create_fraud_alert!(tree, @date)
    end

    true
  # Не вада цього дерева: база, що зникла, і рядок, який щойно поклав паралельний прохід. Проковтнуті, вони лишали добу
  # без дерева, а чанк — «успішним», і добір її вже не питав. Тож чанк падає, і повтор переписує добу начисто [ARCH.59].
  rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::ConnectionFailed, ActiveRecord::RecordNotUnique
    raise
  rescue StandardError => e
    Rails.logger.error "🛑 [Insight] Помилка для Дерева #{tree.did}: #{e.message}"
    false
  end

  # 🔴 ІНЕРТНИЙ, і це ОГОЛОШЕНО, а не випадково. Дизайн вимагає ДВОХ незалежних
  # осей відхилення від кластерного базлайну, і вимога несуча: одна вісь означає
  # «це дерево тепліше за сусідів», а так буває з краю насадження на сонці — гард
  # на одній осі виробляв би хибні звинувачення, тобто був би ГІРШИЙ за мовчання.
  # Другої осі сьогодні немає: `sap_flow` не мав жодного писача (нема в жодному
  # wire-форматі) і знятий. Доти безпеку тримала АРИФМЕТИКА — `AVG` по самих NULL
  # давав 0.0, і гард мовчки коротко замикався; тепер причина названа.
  #
  # ⚠️ Наслідки не косметичні — `is_fraud` обнуляє `final_growth` і виставляє
  # `stress_index = 1.0`, тобто хибне звинувачення стирає дереву добу.
  # ⊕ Іншого антифроду немає: DCI (device-Z ≡ server-Z, лише ECB-ера) ловить збиту
  # прошивку, а того, хто завжди каже «гомеостаз», пропускає (`03_04 §7.3`).
  # 🔓 Тригер повернення: поява ДРУГОГО виміряного пер-деревного сигналу.
  def detect_fraud?(_stats, _baseline)
    false
  end

  # 🔴 [ARCH.103] Нуль викликачів у `app/` — але це residual ЗНЯТТЯ, не забуття:
  # єдиним споживачем була фрод-арифметика, оголошена інертною двома методами вище.
  # Лишено з тригером, а не зрізано, тим самим рішенням, що й сусід `detect_fraud?`:
  # утиліта чиста, і оживе автоматично разом із гардом, коли зʼявиться другий
  # виміряний пер-деревний сигнал. ⛔ Не додавай сюди виклику раніше за нього.
  # 🔓 Тригер той самий, що в `detect_fraud?` вище.
  def calculate_deviation(value, base)
    return 0.0 if base.zero?
    ((value - base).abs / base).round(4)
  end

  # [VPD weather-confounder gate — 04_02 §VPD, 05_05 §7] DISCOUNT-ONLY.
  # Designed to lower stress_index when a depressed direct signal is explained by
  # WEATHER, not disease: saturated air (rain/fog → low VPD) gives near-zero
  # transpiration pull, so a HEALTHY tree legitimately slows. Never RAISES stress
  # (discount-only invariant). The «a humid spell would cross the slash threshold»
  # counterfactual that stood here assumed a sap term the heuristic no longer has —
  # without a direct signal it gives no verdict at all, `nil` passes through (05_05 §7).
  #
  # ⛔ A per-condition INERT list and «activate after firmware VPD + calibration» stood
  # here; they described a gate this method no longer is. It returns its input
  # unchanged, and what keeps it shut is STRUCTURAL — reason and trigger (a direct
  # measurement of the tree that weather can mimic, not VPD calibration) are in the comment right above the method
  # (04_02 §VPD). We still ship NO guessed kPa threshold into any verdict path.
  # The ML-retrain dependency is gone with its subject (00_07 E.52). NB: the
  # heuristic ignores sap entirely (GAP, 05_05 §7), and `delta_t` measures the
  # cell, not the tree — when the trigger lands, the gate's test is a SIGNED
  # deviation of the direct measurement (a slowdown, not |dev|).

  # 🔴 ІНЕРТНИЙ, і причина названа. Гейт існує, щоб ЗНИЖУВАТИ стрес, коли
  # пригнічений прямий сигнал пояснюється погодою (насичене повітря → нульова
  # транспіраційна тяга), а не хворобою. Тобто його передумова — ДВА входи:
  # погода І пряме відхилення стану дерева. Другого немає: `sap_flow` не мав жодного
  # писача і знятий, а дисконтувати стрес лише за вологим днем означало б
  # вибачати посуху погодою без жодного підтвердження з дерева.
  # ⚠️ Напрямок несучий: гейт тільки ЗНИЖУЄ, тож його інертність безпечна —
  # вона лишає стрес як є, а не вигадує його.
  # 🔓 Тригер: прямий вимір стану дерева, який погода може імітувати (TWD дендрометра · еталонний sap-flow).
  def apply_weather_confounder(stress_index, _avg_vpd)
    stress_index
  end

  # ⚠️ Порядок фіч БУВ контрактом із тренером — ⛔ тренера НЕМАЄ в дереві з
  # 2026-09-05 (`lib/tasks/ai_train.rake` знято разом із бекендним ML-шаром), тож
  # контрагента в цього контракту сьогодні не існує. Рядок стояв теперішнім часом
  # ще й після присуду, який ЦЕЙ САМИЙ коментар цитує двома рядками нижче.
  # Заводячи тренера знову — віднови й обов'язок міняти обидва боки одним ходом.
  # ⚖️ [E.64 · У-ВЕЙ, ⚖️ founder 2026-09-05] ML-гілку ЗНЯТО, а не обгороджено.
  # Гігієна фіч лишила вектор із двох, і вимір показав, що легітимних входів
  # сьогодні НУЛЬ: `max_acoustic` не має апаратного джерела — і з HW.30
  # (⚖️ 2026-09-29) не матиме за КОНСТРУКЦІЄЮ: пʼєзо з Солдата зрізано, байт
  # на дроті завжди 0 (`02_01 §6`). `avg_temp`
  # евристика вже відкинула як погодний конфаунд. Модель, натренована зараз,
  # вивчала б шум під іменем здоровʼя — і, на відміну від евристики (вердикту без
  # прямого сигналу не виносить зовсім), здатна винести вердикт.
  # ⛔ Гейт (`kill-switch` / відмова при малій арності) розглянуто й ВІДХИЛЕНО:
  # це процесний шар навколо механізму, який не має підстави існувати —
  # `00_08 §5` / [У-ВЕЙ, ⚖️ 08-09]. Прибрати дешевше, ніж стерегти.
  # ⏳ **ПОДІЯ ПОВЕРНЕННЯ названа (амана — відкладення без строку стає відмовою):**
  # перший польовий кадр, що несе ПРЯМИЙ сигнал стану дерева (TWD дендрометра —
  # HW.54; `sap_flow` — лише після вимірювача сокоруху в BOM і wire-ревізії,
  # ARCH.102; `vpd_index` — конфаундер, не прямий сигнал); оголошує її той, хто
  # закриває ту ногу. Доти вердикту про стрес
  # НЕМАЄ — метод нижче повертає `nil`.
  #
  # ⚖️ [E.64 · (Б), ратифіковано founder 2026-10-10, `05_05 §7`] Стрес = лише ПРЯМІ
  # сигнали, а жодного не задротовано — тож вердикту немає, і це `nil`, НЕ 0.0:
  # 0.0 — виміряний нуль, з якого `Cluster#recalculate_health_index!` зробив би
  # «здоровʼя 100 %», хроніка — «глибокий гомеостаз», а Celo-гейт — виплату [⊕ гейт знято зрізом W5].
  # Останнім знято член статусу (0.6 на stress/anomaly): статус — категорія z
  # нашого `K_seed` (межа (Б): I(статус; здоровʼя | входи) = 0), тобто лотерея зерна
  # на ≈ 11–27 % чесних дерев-діб. Раніше тим самим шляхом пішли z і ambient temp
  # (конфаунди), акустика (HW.30: пʼєзо зрізано, байт завжди 0), `sap_flow` (писача
  # не було) і vm_error (SLASH-1: софт-збій ≠ стрес).
  # 💰 Ціна ратифікована разом із присудом: Celo-винагорода спільноти стоїть на паузі
  # для всіх кластерів (`Celo::CommunityRewardService` тримає виплату на `nil`) до
  # першого прямого сигналу [⊕ рейку Celo знято зрізом W5 — ця ціна більше нічого не
  # тримає]. Вердиктів за стресом після зрізів W3 (страховий Trigger-1) і W2 (слешинг)
  # не лишилось.
  # 🔓 Член повертається лише на ПРЯМОМУ вимірі (TWD дендрометра · еталонний sap-flow,
  # `05_05 §7`), не з новою
  # калібровкою статусу; хто його задротовує, той і вирішує, що повертати тут.
  def calculate_stress_index(_stats)
    nil
  end

  def aggregate_clusters!(cluster_ids)
    Cluster.where(id: cluster_ids).find_each do |cluster|
      aggregate_cluster!(cluster)
    end
  end

  # Створює cluster-level AiInsight на основі tree-level інсайтів.
  # Використовується як у синхронному perform, так і в батчевому process_cluster_batch.
  #
  # 🔴 [ARCH.84] Цей рядок — СЕРЕДНЄ по деревах, що вийшли в ефір, тож він правдивий
  # про них і НІМИЙ про решту. Доти єдиним місцем, де ця різниця взагалі існувала,
  # була ПРОЗА `summary` («Оброблено N вузлів»): кластер із одним виміряним деревом
  # із пʼяти давав той самий `stress_index`, той самий `clusters.health_index` і те
  # саме `Cluster.health_coverage(measured: 1, total: 1)`, що й кластер, виміряний
  # повністю — виміряно рантаймом, обидва кінці діапазону дали ІДЕНТИЧНИЙ машинний
  # вивід. А читач цього числа несучий: `Cluster#recalculate_health_index!` (звідти в
  # поле `health_index` API кластера, `ClusterBlueprint`); комерційний `backing_asset`
  # знято з договором NaaS (ARCH.123), виплату Celo й пін Filecoin — зрізом W5 (DOC-T.131).
  # ⊕ Форма ліку НЕ нова: `ApplicationComponent#measurement_coverage` уже несе це
  # правило дослівно, а `Cluster.health_coverage` — його ратифікований зразок ПОВЕРХОМ
  # ВИЩЕ (`04_01 §3`). Бракувало саме кластерного члена родини.
  #
  # ⚠️ Популяція — `trees.active`. Доти писач брав `cluster.trees`
  # цілком, тож інсайт мертвого дерева входив у середнє ЖИВОГО лісу — те саме
  # «кладовище розбавляло», що ⚖️ 2026-07-30 зняв на слешинг-шляху й не зняв тут.
  # ⚠️ `total` іде ЖИВИМ `COUNT`, а не денормалізованим `active_trees_count`: рядок
  # годує показ і доказ, а лічильник тримають колбеки, які `update_all`/`update_columns`
  # обходять.
  #
  # ✅ [SLASH-1] Стеля ЗНЯТА 2026-08-25 — усі чотири величини рахують ДЕРЕВА.
  #
  # Доти тут стояло чесне застереження: `average(:stress_index)`/`sum(:total_growth_points)`
  # усереднювали РЯДКИ, тоді як `measured`/`fraud` рахували ДЕРЕВА, — і воно ж пояснювало,
  # чому це не живий дефект: тотальний `delete_all` на початку `#perform` зносить дубль
  # раніше, ніж той доживе до підрахунку. Підстава лишається правдивою; змінилось те, що
  # вона більше нічого не тримає — розходження знято В КОДІ, а не відкладено до тригера.
  #
  # 🔑 Чому не «дочекатись першого писача поза сервісом»: розходження осідало б у
  # НЕЗВОРОТНОМУ артефакті (`Filecoin::ArchiveService` пінив кластерний рядок в IPFS як
  # доказ), тобто ціна помилки тут не «неточний екран», а «доказ, що бреше про власне
  # покриття» — при тому, що `measured_trees` лежить у тому самому об'єкті й робить
  # розходження видимим аудиторові. Для такої поверхні латентність не є пом'якшенням.
  # ⊕ [DOC-T.131 · W5] Пін, на якому стояла ця підстава, знято зрізом W5; розходження
  # вже знято в коді, тож рішення від цього не зрушує.
  def aggregate_cluster!(cluster)
    active_tree_ids = cluster.trees.active.select(:id)

    tree_insights = AiInsight.where(
      analyzable_type: "Tree",
      analyzable_id: active_tree_ids,
      insight_type: :daily_health_summary,
      target_date: @date
    )

    # 🔴 [SLASH-1] ПРЕ-АГРЕГАЦІЯ НА ДЕРЕВО — одиниця лічби тут «дерево», ніколи «рядок».
    #
    # Unique-індекс `idx_ai_insights_unique_report` несе `model_source`, тож ДВА інсайти
    # на одне дерево за ту саму добу легальні за дизайном (oracle-consensus); до 2026-12-24 він ще й не
    # зводив порожніх джерел, а генератор пише саме такі. Доти `average`/`sum`
    # нижче йшли по РЯДКАХ, тобто дерево з двома джерелами діставало ПОДВІЙНУ вагу.
    # Сусідні лічильники (`measured_trees`, `fraud_trees`) цю вісь уже тримали через
    # `.distinct` — тобто загроза була відома репо, а числові поля лишались відкритими.
    #
    # ⚠️ Ціна не «клієнтське число на екрані»: рядок читають `health_index` і виплата
    # (доти ще й пін IPFS ЯК ДОКАЗ — знятий зрізом W5), тобто він стверджував би «середнє
    # по N деревах», рахуючи по M ≥ N рядках — і саме `measured_trees` робить розходження
    # видимим.
    #
    # 🔑 Агрегати РІЗНІ, бо семантика різна:
    #   • `stress_index` — ОЦІНКА: кілька джерел про одне дерево зводяться СЕРЕДНІМ;
    #   • `total_growth_points` — ЛІЧИЛЬНИК виміряного за добу, не оцінка: усереднення
    #     вигадало б проміжне число, тож береться MAX (повніше врахування телеметрії).
    per_tree = tree_insights.group(:analyzable_id).pluck(
      Arel.sql("AVG(stress_index)"),
      Arel.sql("MAX(total_growth_points)")
    )

    measured_trees = per_tree.size
    return if measured_trees.zero?

    # ⚖️ [E.64 (Б)] Середнє стверджує про ВСІХ `measured_trees` — пара покриття їде поруч, —
    # тож рахується лише тоді, коли стрес виміряно в КОЖНОГО свідка,
    # інакше `nil`. Доти тут стояв `avg.to_f`, і NULL-стрес дерева ставав виміряним
    # нулем: кластер, якого ніхто не міряв, діставав «здоровʼя 100 %» (backend #64).
    # ⚠️ Фрод-дерево (1.0) серед невиміряних теж дає `nil`: фрод-сигнал кластера живе в
    # `fraud_trees` нижче, не в середньому стресу (сьогодні інертно — `detect_fraud?`).
    stresses = per_tree.map(&:first)

    total_trees = cluster.trees.active.count
    # ⚡ [ОПТИМІЗАЦІЯ]: Використовуємо boolean колонку замість JSONB @> оператора
    fraud_trees = tree_insights.where(fraud_detected: true).select(:analyzable_id).distinct.count

    summary = if fraud_trees > 0
                "⚠️ Сектор #{cluster.name}: Виявлено #{fraud_trees} вузлів із фрод-телеметрією."
    else
                "Сектор #{cluster.name}: Оброблено #{measured_trees} вузлів."
    end

    AiInsight.create!(
      analyzable: cluster,
      insight_type: :daily_health_summary,
      target_date: @date,
      stress_index: stresses.all? ? (stresses.sum(&:to_f) / measured_trees).round(3) : nil,
      total_growth_points: per_tree.sum { |_, gp| gp.to_i },
      summary: summary,
      # [SEC.18] `fraud_trees` тут, а не лише в прозі `summary`: саме ця магнітуда
      # їхала в IPFS-доказ ВСЕРЕДИНІ речення, разом із `cluster.name` (пін знято
      # зрізом W5). Число лишається структурним.
      reasoning: { measured_trees: measured_trees, total_trees: total_trees, fraud_trees: fraud_trees }
    )
  end

  def measured_day?(stats)
    stats&.measured_rows.to_i.positive?
  end

  def generate_summary(status, temp, z)
    return "ЗБІЙ ПРОШИВКИ: пристрій не зміг порахувати біостатус (mruby VM error) — потрібен re-flash/OTA." if status == 3
    # [FW.66 (Б)] CCM-рядок Z не має, а код 0 там — лише «контракт відпрацював»: речення нижче твердили б про
    # положення, якого за добу ніхто не рахував.
    return "Z за добу не рахувався: ні про його положення, ні про стан дерева цей запис нічого не каже." if z.nil?

    case status
    # ⛔ Рядок називає СТАН, не причину: атрактор класифікує положення Z відносно
    # обвідної (03_04 §4.2) і про світ за цим сигналом не свідчить. Доти тут стояли
    # «хвороба або шкідники» (класу «комаха» в TinyML немає взагалі) та «реагує на
    # зовнішнє середовище» при супутній температурі — обидва читались як діагноз,
    # і обидва йдуть у `AiInsight#summary` просто на екран.
    when 2 then "АНОМАЛІЯ: Z вийшов за обвідну гомеостазу; причину сигнал не називає."
    # [E.64] Та сама заборона — і на цій гілці її бракувало: «СТРЕС» тут імʼя ПОЛОЖЕННЯ Z,
    # а пристрійний статус живий і морозом, і спекою, тож супутня температура поруч без
    # застереження читалась би діагнозом («стрес від морозу»).
    when 1 then "СТРЕС: Z нижче критичного мінімуму; причину сигнал не називає (#{temp ? "супутня температура #{temp.round(1)}°C" : 'температуру не виміряно'})."
    # ⛔ [E.64] Дзеркало заборони вище, і воно було пропущене: позитивна гілка
    # виносила з того самого Z вердикт «стан ідеальний». Атрактор свідчить про
    # ПОЛОЖЕННЯ Z, і мовчання про аномалію не є твердженням про здоровʼя.
    else "ГОМЕОСТАЗ: Z у межах обвідної; про здоровʼя дерева цей сигнал не свідчить."
    end
  end
end
