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
#      приспати, зняти чи оголосити мертвим може лише людина (смерть — під підписом
#      атестатора, E.20) — «слухай, не карай».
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
    # Кінець мовчанки Королеви пише лише її повернення, а цей прохід міг його випередити: без кінця дерева, яких вона ще
    # не переслала, дістали б повістки всі разом.
    Gateway.online.declared_silent.find_each { |gateway| GatewayStalenessSweepWorker.return_to_service!(gateway) }

    flagged   = escalate_silent_trees(threshold)
    resolved  = resolve_returned_trees(threshold)

    publish_state
    # [S2.4] Штамп ПІСЛЯ обох операцій: він свідчить не «воркер стартував», а
    # «прохід дійшов до кінця» — інакше падіння на середині лишало б свіжий
    # штамп над застиглим числом, тобто брехало б переконливіше за відсутність.
    SilkenNet::Metrics::TREE_SWEEP_TIMESTAMP.set(Time.current.to_i)

    Rails.logger.info(
      "🌳 [SILENCE-1] Tree staleness sweep: flagged=#{flagged} resolved=#{resolved} " \
      "(поріг #{threshold.in_hours.round} год)"
    )
  end

  # Ґейдж P1 каже рівно те, що обіцяє його правило: скільки повісток відкрито. Усіх мовчазних дерев він не лічить — у
  # глухому кластері повісток свідомо немає, а про нього вже кричить P0.
  def publish_state
    SilkenNet::Metrics::TREES_SILENT.set(EwsAlert.unresolved.alert_type_field_audit.where(message_key: SILENCE_MESSAGE_KEY).count)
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

  # Мовчазні дерева, про які людині ще не сказано, → field_audit. Анти-джойн
  # тримає прохід дешевим (дедуп-guard у escalate_field_audit! лишається — метод
  # safe standalone).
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
    dark_ids = dark_cluster_ids
    scope = silent_without_audit(threshold)
    scope = scope.where("cluster_id IS NULL OR cluster_id NOT IN (?)", dark_ids) if dark_ids.any?
    silences = queen_silences_since(scope.minimum(:last_seen_at))
    scope.includes(:cluster).find_each do |tree|
      next if audible_silence(tree, silences.fetch(tree.cluster_id, [])) < threshold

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

  # «Сказано» — повістка стоїть або її щойно закрила людина, а дерево відтоді не озивалось: нова мовчанка паузи не має.
  def silent_without_audit(threshold)
    audits = EwsAlert.alert_type_field_audit.where("ews_alerts.tree_id = trees.id")
    this_silence = audits.where(message_key: SILENCE_MESSAGE_KEY).where("ews_alerts.created_at > trees.last_seen_at")
    Tree.silent(threshold).where.not(audits.unresolved.or(this_silence.closed_by_person_lately).arel.exists)
  end

  # Скільки зі своєї тиші дерево було КОМУ чути: лише вона про нього й свідчить. Мовчанку Королеви віднімаємо, якщо
  # почалась вона вже після останнього кадру дерева; озвалось воно пізніше — його чує інша, і далі тиша його власна.
  #
  # 🔴 Віднімаємо сам час, а не глушимо кластер на поріг після кожного закриття: тоді одна мовчанка на добу — чи
  # Королева, що взимку мовчить щоночі, — тримали кластер темним без кінця, і вкрадене дерево повістки не діставало
  # ніколи. Повернення шторму теж не дає: перший флаш несе до 50 записів CIFO, а решта дерев має на відгук майже
  # цілий поріг — тиша, набрана до мовчанки, лишається з ними.
  def audible_silence(tree, silences)
    counted_until = tree.last_seen_at
    inaudible = silences.sum do |from, to, told_at|
      next 0 if told_at < tree.last_seen_at

      start = [ from, counted_until ].max
      counted_until = [ counted_until, to ].max
      [ to - start, 0 ].max
    end
    Time.current - tree.last_seen_at - inaudible
  end

  # { кластер => [[від, до, коли сказано], …] } за тривогами про Королеву, найстаріші перші. Кінець — повернення: машина
  # закриває рядок саме тоді, а на закритий людиною його дописує `EwsAlert.silence_ended!` — власне повернення Королеви,
  # а доти перший голос кластера. Не дописано — кінець тут закриття: її більше не чекають, а кластер далі чує інша.
  # Початок — коли сплинуло вікно живості, а не коли народився рядок: лежав увесь стек — свіп помітив мовчанку вже на
  # старті, і години до того лягли б деревам. Але «дерево озвалось пізніше» судить рядок: батч, що перечекав у повторах,
  # пишеться після нього, і голос дерева в тому проміжку ще не свідчить про іншу Королеву.
  # ⛔ Нагадування не рахуються: мовчанку вже описує перша тривога, а нагадування про мертву Королеву стоїть, доки його
  # не закриють, і ховало б дерево сусідки, що замовкло незадовго до нього.
  # ⚠️ Стеля: котра Королева чула дерево, тут не питаємо, тож так само ховає й перша тривога: дерево сусідки, що замовкло
  # за добу до смерті Королеви, чекає, доки тривогу про неї закриють.
  def queen_silences_since(moment)
    return {} if moment.nil?

    EwsAlert.where(alert_type: EwsAlert::COMMS_SILENCE_TYPES, created_at: moment..)
            .where.not(message_key: GatewayStalenessSweepWorker::REMINDER_MESSAGE_KEYS)
            .pluck(:cluster_id, :message_params, :created_at, :resolved_at)
            .each_with_object({}) { |(cluster_id, params, told_at, closed_at), silences|
      last_seen_at, returned_at, cluster_heard_at =
        params.values_at("last_seen_at", "returned_at", "cluster_heard_at").map { |iso| Time.zone.iso8601(iso) if iso }
      from = [ told_at, (last_seen_at + Gateway::LIVENESS_WINDOW_S if last_seen_at) ].compact.min
      (silences[cluster_id] ||= []) << [ from, returned_at || cluster_heard_at || closed_at || Time.current, told_at ]
    }.each_value { |rows| rows.sort_by!(&:first) }
  end

  # 🔴 [ARCH.110] Фільтр за `SILENCE_ASSERTING_KEYS` несучий, а не оптимізація.
  # Доти сюди входив БУДЬ-ЯКИЙ cluster-level `field_audit`, тож slash-freeze,
  # порожній баланс чи озброєний страховий кандидат викидали ВСІ дерева кластера
  # з dead-man switch'а — тиша глушилась грішми, і машинного резолвера для
  # cluster-level `field_audit` не існує (`resolve_returned_trees` бʼє
  # `joins(:tree)`), тож глушник жив, доки алерт не закриє людина.
  # Канон [`06_08 §1.3`] описував намір саме так («cluster-level field_audit
  # (blackout)») — код лише тепер його виконує.
  def dark_cluster_ids
    audited = EwsAlert.unresolved.where.not(cluster_id: nil)
                      .where(alert_type: :field_audit, tree_id: nil, message_key: EwsAlert::SILENCE_ASSERTING_KEYS)
                      .distinct.pluck(:cluster_id)
    audited | deaf_cluster_ids
  end

  # Кластери, яких зараз не чує ЖОДНА Королева, — за станом шлюзів, без огляду на рядок тривоги: його могла закрити
  # людина, а до найближчого проходу свіпу шлюзів його ще й немає.
  # ⛔ «Хоч одна мовчить» замало: стану списання в шлюзу немає (ARCH.76), тож замінена Королева
  # осліпила б сторожа дерев назавжди поруч із живою.
  def deaf_cluster_ids
    Gateway.offline.where.not(last_seen_at: nil)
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
