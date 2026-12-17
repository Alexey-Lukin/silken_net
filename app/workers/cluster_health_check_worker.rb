# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# Нічний прохід по кластерах: перерахунок кешованого `health_index` за добу звіту і звірка
# денормалізованого лічильника дерев. ⊕ [DOC-T.131 · W2] Добовий суд договорів NaaS
# (`NaasContract#check_cluster_health!` → повістка «блекаут кластера») знято зрізом W2
# (⚖️ founder 2026-12-03, Q2-(А)); його три діри ведуть ноги `00_07` SILENCE-1 і S2.4.
class ClusterHealthCheckWorker
  include Sidekiq::Job
  # Використовуємо чергу за замовчуванням. 3 ретраї — достатньо для логічних перевірок.
  sidekiq_options queue: "default", retry: 3

  def perform(date_string = nil)
    # [ARCH.100] Доба = доба, якою інсайти ЗАПИСАНІ (`AiInsight.reporting_date`), а не
    # «вчора» в поясі кожного кластера. Доти тут стояв per-tenant якір під обіцянкою
    # «система масштабується від Бразилії до Індонезії» — і вимір показав протилежне:
    # Індонезія (UTC+7) збігалась, Бразилія (UTC−3) промахувалась ЩОНОЧІ, бо о 02:00 UTC
    # її локальне «вчора» на добу старше за те, яким агрегатор штампував інсайти.
    target_date = date_string.present? ? Date.parse(date_string) : AiInsight.reporting_date

    # Кешований health_index і звірка лічильника — одним проходом, однією добою. Першим
    # здоровʼя кластерів із даними доби перераховує кінець чанка `GenerateClusterInsightWorker`
    # (ARCH.59 лік 1); цей прохід — запасний і єдиний для кластерів без даних доби.
    Cluster.find_each do |c|
      c.recalculate_health_index!(target_date)
      audit_active_trees_count!(c)
    end
  end

  private

  # 🔴 [SLASH-1] Звірка денормалізованого `active_trees_count` із живим COUNT.
  #
  # Предмет — ПОКАЗ: лічильник (з аліасом `Cluster#total_active_trees`) читають API
  # договорів і кластерів, блупринт кластера, сторінки кластера, договору й організації,
  # списки дерев і шлюзів. Без звірки число на екрані дрейфувало б без детектора.
  # Тригер і розмір вироку лічильник не годував і раніше (ті читали тих, хто свідчив, і живий
  # COUNT), а маршрут добового суду — так: `DailyHealthRouter#skipped?`/`#blackout?` читали саме
  # його, тож кластер зі зʼїхалим у нуль лічильником до вироку не доходив. Обидва знято зрізом
  # W2 2026-12-03; лишився показ.
  #
  # ⚖️ Чому ЗВІРКА, а не живий COUNT на кожному показі: вимір 2026-08-25 показав, що
  # реалізованих bypass-сайтів **нуль** (єдиний `update_all` по `Tree` пише `last_seen_at`),
  # тож це сліпота, а не діра, і платити за неї COUNT-ом на кожному рядку списку (саме
  # тому колонка й з'явилась) було б дорожче за неї саму.
  # ⛔ І гейт на bypass відкинуто виміром: `update_all(sql)` зі змінною статично не
  # читається, тож детектор був би сліпий рівно до найнебезпечнішої форми.
  #
  # Носій їде в проході, що вже обходить кластери, — нуль воркерів, нуль розкладу.
  #
  # 🔴 [S2.4] Лічильник читається СВІЖИМ, а не з пачки `find_each`: знімок пачки старшає на час
  # перерахунку попередніх кластерів, і дерево, додане в цьому вікні, давало хибну розбіжність ±1.
  # Звірений кластер СКИДАЄ свій ряд у 0, але лише той, що цей процес уже тримає: ставити нуль
  # кожному кластеру означало б серію на кожен `cluster_id` (кардинальність), а скидання тримає
  # множину рядів рівною множині кластерів, що колись дрейфували. Повне воно, доки чергу
  # `default` слухає один процес (06_08 §2.5) — межа й підстава — 06_03 §2.9.
  def audit_active_trees_count!(cluster)
    cached = Cluster.where(id: cluster.id).pick(:active_trees_count).to_i
    live = cluster.trees.active.count
    labels = { cluster_id: cluster.id.to_s }
    if cached == live
      gauge = SilkenNet::Metrics::CLUSTER_TREE_COUNT_DRIFT
      # Один знімок на прохід: `values` копіює весь хеш ґейджа, а після масового дрейфу копія на
      # кожен кластер зробила б прохід квадратичним. Ряд, народжений уже після знімка, скине наступний.
      @held_drift_series ||= gauge.values.keys.to_set
      gauge.set(0, labels: labels) if @held_drift_series.include?(labels)
      return
    end

    Rails.logger.error "🔢 [tree-count drift] Кластер ##{cluster.id}: active_trees_count=#{cached}, " \
                       "живий COUNT=#{live} — екрани показують хибне число дерев. " \
                       "Найімовірніша причина — писач статусу/кластера в обхід Tree-колбеків."
    SilkenNet::Metrics::CLUSTER_TREE_COUNT_DRIFT.set(live - cached, labels: labels)
  rescue StandardError => e
    # Прилад: збій звірки не сміє валити перерахунок решти кластерів.
    Rails.logger.warn "⚠️ [tree-count drift] Звірка лічильника кластера ##{cluster.id} не вдалась: #{e.message}"
  end
end
