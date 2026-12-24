# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [SILENCE-1] Dead-man switch Солдата: Rails сам детектить аномальну тишу вузла,
# не чекаючи, доки замовкне ВЕСЬ кластер (детектор лише cluster-wide зникнення
# пропустив би вкрадене/мертве дерево, доки сусіди цокочуть).
# Per-Soldier дзеркало GatewayStalenessSweepWorker [ARCH.54 Шар 0] — відмінності
# (канон 06_08 §1.3):
#
#   1. Поріг — SystemParameter :tree_silence_threshold_hours, 24h [transitional] до
#      періоду WUT: на первинному елементі енергогейта немає, delta_t = період
#      пробудження (± зсув щоциклу, ⚖️ 2026-12-19, 03_01 §1.10), тож поріг
#      деривуватиметься з каденсу, найдовший проміжок — P + J (06_08 §1.3;
#      01_03 §4, ⊕ Б4; 00_07 FW.49 · SILENCE-1).
#   2. Носій = per-tree :field_audit (причина невизначена — їхати слухати), НЕ новий
#      alert-тип: тиша — відсутність сигналу, не вирок. Статус дерева НЕ чіпаємо:
#      dormant, removed і deceased ставить людина (смерть — під підписом атестатора,
#      E.20) — «слухай, не карай».
#
# Симетрія: вузол знову в ефірі → машинний resolve! (user: nil → resolved_by NULL,
# дискримінатор gap-E) — транзієнтна тиша не жене лісника.
class TreeStalenessSweepWorker
  include Sidekiq::Job
  # alerts(2): народжує life-safety сигнали EWS (той самий ярус, що Queen-sweeper);
  # сам прохід — кілька легких запитів.
  sidekiq_options queue: "alerts", retry: 2

  # [ARCH.99] Число НЕ повторюємо: дім транзиційного порога — `Tree::SILENCE_THRESHOLD`,
  # той самий, що годує `scope :silent` і `Tree#fresh_signal?` у в'ю. Доти воркер ніс
  # власну «24», і кожен, хто рухав би поріг, мусив би вгадати, скільки домів у числа.
  DEFAULT_THRESHOLD_HOURS = Tree::SILENCE_THRESHOLD.in_hours.to_i

  # [SILENCE-1] Джерельний ключ ескалацій ЦЬОГО воркера — писач (escalate_silent_trees)
  # і резолвер (resolve_returned_trees) мусять ділити один дім, інакше звуження резолва
  # тихо розійдеться з тим, що воркер пише.
  SILENCE_MESSAGE_KEY = "tree_silent"

  def perform
    threshold = silence_threshold
    flagged   = escalate_silent_trees(threshold)
    resolved  = resolve_returned_trees(threshold)

    SilkenNet::Metrics::TREES_SILENT.set(Tree.silent(threshold).count)
    # [S2.4] Штамп ПІСЛЯ обох операцій: він свідчить не «воркер стартував», а
    # «прохід дійшов до кінця» — інакше падіння на середині лишало б свіжий
    # штамп над застиглим числом, тобто брехало б переконливіше за відсутність.
    SilkenNet::Metrics::TREE_SWEEP_TIMESTAMP.set(Time.current.to_i)

    Rails.logger.info(
      "🌳 [SILENCE-1] Tree staleness sweep: flagged=#{flagged} resolved=#{resolved} " \
      "(поріг #{threshold.in_hours.round} год)"
    )
  end

  private

  # Fail-safe до дефолту: misconfig значення (boolean/json/non-numeric string →
  # nil або ≤0) тихо давав би threshold→0 і flag'нув би ВЕСЬ флот — гірше за креш.
  def silence_threshold
    raw = SystemParameter.current(:tree_silence_threshold_hours, default: DEFAULT_THRESHOLD_HOURS)
    hours = Float(raw, exception: false)
    hours = DEFAULT_THRESHOLD_HOURS unless hours&.positive?
    hours.hours
  end

  # Мовчазні дерева без активної per-tree ескалації → field_audit. Анти-джойн
  # тримає прохід дешевим (дедуп-guard у escalate_field_audit! лишається — метод
  # safe standalone); `.where.not(tree_id: nil)` у сабквері ОБОВ'ЯЗКОВИЙ — інакше
  # cluster-level рядок (tree_id NULL) отруює NOT IN і скоуп порожніє.
  #
  # Dark-cluster suppression (анти-шторм, корельована тиша): gateway на кластер
  # один, дерев — тисячі. Queen падає → через поріг УВЕСЬ кластер «мовчазний» →
  # без глушника прохід породив би N critical-алертів + N notification-джобів +
  # N Phlex-рендерів разом. Per-tree тиша інформативна лише коли кластер ЧУЄ
  # (сусіди цокочуть, це дерево — ні); known-dark кластер уже ескальований
  # cluster-рівнем (queen_offline/uplink_lost — Queen-sweeper детектить за
  # хвилини, задовго до tree-порога; або cluster-level field_audit із
  # `SILENCE_ASSERTING_KEYS` — з ARCH.123 продюсера немає, наступний — детектор SILENCE-1).
  # Стеля: некорельований масовий перетин порога (глушилка при живій Королеві)
  # глушником не покритий — крона флотового блекауту з ARCH.123 немає; розкид
  # delta_t розмазує його в часі, cap не вводимо (YAGNI до реального інциденту).
  def escalate_silent_trees(threshold)
    count = 0
    dark_ids = dark_cluster_ids(threshold)
    scope = silent_without_audit(threshold)
    scope = scope.where("cluster_id IS NULL OR cluster_id NOT IN (?)", dark_ids) if dark_ids.any?
    scope.includes(:cluster).find_each do |tree|
      silent_for_h = ((Time.current - tree.last_seen_at) / 1.hour).round
      alert = EwsAlert.escalate_field_audit!(
        cluster: tree.cluster, tree: tree,
        message_key: SILENCE_MESSAGE_KEY,
        message_params: { did: tree.did, silent_for_h: silent_for_h,
                          last_seen_at: tree.last_seen_at.utc.iso8601, threshold_h: threshold.in_hours.round }
      )
      if alert
        SilkenNet::Metrics::TREE_SILENCE_TOTAL.increment
        count += 1
      end
    end
    count
  end

  def silent_without_audit(threshold)
    Tree.silent(threshold).where.not(
      id: EwsAlert.unresolved.alert_type_field_audit.where.not(tree_id: nil).select(:tree_id)
    )
  end

  # Кластери, де тиша дерева про саме дерево не свідчить:
  #   1. активна comms-тривога (Queen мовчить/без uplink) або cluster-level Field-Audit, що
  #      СТВЕРДЖУЄ нечутність, — кластер ВЖЕ ескальовано;
  #   2. comms-тривогу закрито менш ніж поріг тому: перший флаш Королеви, що повернулась, несе
  #      до 50 записів CIFO, решту вона ще не переслала, — тож тиша дерев рахується від
  #      закриття, а не від часу, коли їх чула Королева ДО мовчанки;
  #   3. `deaf_cluster_ids` — за СТАНОМ шлюзів, без огляду на рядок тривоги.
  # 🔴 Доти глушник тримався лише на (1): закритий рядок — людиною при мертвій Королеві чи
  # машиною в мить її повернення — за пʼять хвилин давав критичну повістку й лист на КОЖНЕ дерево.
  # ⚠️ Стеля (2): якщо тривогу закрила людина, а Королева повернулась під кінець цього вікна,
  # поблажки деревам лишається менше за поріг — моменту повернення поза тривогою не пише ніхто.
  # ⚠️ Нагадування про мертву Королеву поруч із ЖИВОЮ не рахується: воно вертається щодоби, доки
  # шлюз `faulty`, тож глушило б сторожа всього кластера безстроково. Ціна — разові повістки по
  # деревах, яких чула лише мертва.
  #
  # 🔴 [ARCH.110] Фільтр за `SILENCE_ASSERTING_KEYS` несучий, а не оптимізація.
  # Доти сюди входив БУДЬ-ЯКИЙ cluster-level `field_audit`, тож slash-freeze,
  # порожній баланс чи озброєний страховий кандидат викидали ВСІ дерева кластера
  # з dead-man switch'а — тиша глушилась грішми, і машинного резолвера для
  # cluster-level `field_audit` не існує (`resolve_returned_trees` бʼє
  # `joins(:tree)`), тож глушник жив, доки алерт не закриє людина.
  # Канон [`06_08 §1.3`] описував намір саме так («cluster-level field_audit
  # (blackout)») — код лише тепер його виконує.
  def dark_cluster_ids(threshold = silence_threshold)
    placed  = EwsAlert.where.not(cluster_id: nil)
    # rubocop:disable Rails/WhereNotWithMultipleConditions -- НЕ(І) тут свідоме: відпадає лише пара
    # «нагадування ∧ кластер із живою Королевою», а не кожна з умов окремо.
    comms   = placed.where(alert_type: EwsAlert::COMMS_SILENCE_TYPES)
                    .where.not(message_key: GatewayStalenessSweepWorker::REMINDER_MESSAGE_KEY,
                               cluster_id: Gateway.online.select(:cluster_id))
    # rubocop:enable Rails/WhereNotWithMultipleConditions
    audited = placed.where(alert_type: :field_audit, tree_id: nil, message_key: EwsAlert::SILENCE_ASSERTING_KEYS)

    comms.unresolved.or(comms.where(resolved_at: threshold.ago..)).or(audited.unresolved)
         .distinct.pluck(:cluster_id) | deaf_cluster_ids
  end

  # Кластери, яких зараз не чує ЖОДНА Королева: є `faulty`, що мовчить, а живої немає.
  # ⛔ «Хоч одна faulty» замало: стану списання в шлюзу немає (ARCH.76), тож замінена Королева
  # осліпила б сторожа дерев назавжди поруч із живою.
  def deaf_cluster_ids
    Gateway.faulty.offline.where.not(last_seen_at: nil)
           .where.not(cluster_id: Gateway.online.select(:cluster_id)).distinct.pluck(:cluster_id)
  end

  # Дві resolve-гілки: (1) вузол знову в ефірі — спростовуючий факт = сам ефір;
  # (2) вузол покинув active (dormant = людина приспала, removed/deceased = людина
  # оголосила кінець вузла) — тиша неактивного дерева вже не аномалія (`Tree.silent`
  # його свідомо не бачить), а критичний алерт інакше висів би вічно
  # (last_seen_at такого дерева більше не оновиться).
  #
  # [SILENCE-1 2026-08-30] Резолв звужено до ВЛАСНИХ ескалацій (SILENCE_MESSAGE_KEY):
  # «дерево заговорило» спростовує рівно тишу — воно НЕ спростовує чужу per-tree
  # ескалацію з іншою причиною. Сьогодні множини тотожні (єдиний per-tree продюсер
  # escalate_field_audit! — цей воркер), тож поведінка не міняється; без звуження
  # перший же майбутній per-tree продюсер діставав би тихе авто-закриття своїх
  # алертів першим ефіром дерева, і жоден гейт цього не бачив би.
  def resolve_returned_trees(threshold)
    count = 0
    base = EwsAlert.unresolved.alert_type_field_audit
                   .where(message_key: SILENCE_MESSAGE_KEY).joins(:tree)
    base.where(trees: { last_seen_at: threshold.ago.. })
        .or(base.where.not(trees: { status: :active }))
        .includes(:tree).find_each do |alert|
      tree = alert.tree
      # [I18N.1] Два КЛЮЧІ, не булевий параметр (в іншій мові гілки — різні
      # речення). `status` у params — сирий enum свідомо: це ops-нотатка, і токен
      # тут — ідентифікатор стану, той самий оголошений клас, що токен-параметри
      # алертів (⚖️ у `00_07` I18N.1).
      if tree.active?
        alert.resolve!(key: "tree_returned",
                       params: { did: tree.did, seen_at: tree.last_seen_at.utc.iso8601 })
      else
        alert.resolve!(key: "tree_left_active",
                       params: { did: tree.did, status: tree.status })
      end
      count += 1
    end
    count
  end
end
