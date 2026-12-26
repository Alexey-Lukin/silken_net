# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# = ===================================================================
# 📜 TREE CHRONICLE SERVICE (Digital Life Story)
# = ===================================================================
# Агрегує дані з AiInsight, EwsAlert і MaintenanceRecord (BlockchainTransaction — знято зрізом W1)
# для побудови хронологічної "історії" дерева. Генерує на льоту — жодної нової
# таблиці не потрібно.
#
# [МАСШТАБ]: Рядки дерева читаємо всі, а слова складаємо лише для подій сторінки — вони коштують у рази дорожче за
# рядок. Стелю мають тільки добові звіти: без неї торішня тривога стояла б за сотнями однакових «Гомеостаз».
#
# [i18n]: Всі текстові рядки формуються через TreeChronicle::TextFormatter.
# Мітки alert_type — `alerts.types.*`, решта шаблонів — `trees.chronicle.templates.*`.
#
# Використання:
#   result = TreeChronicleService.call(tree: tree, viewer: current_user, page: 1, per_page: 20)
#   result[:entries]  # => Array<TreeChronicleService::Entry>
#   result[:pagy]     # => Pagy instance
#   result[:older_not_shown]  # => скільки старіших добових звітів лишилось за стелею
class TreeChronicleService < ApplicationService
  # Struct для одного запису хроніки
  Entry = Data.define(:date, :event_type, :icon, :title, :description, :severity, :source_type, :source_id)

  DEFAULT_PER_PAGE = 20
  DAILY_SUMMARIES = 50

  # @param viewer [User, nil] хто читає: імʼя й слова людини — лише тому, хто працює в лісі; `nil` fail-CLOSED
  def initialize(tree:, viewer: nil, page: 1, per_page: DEFAULT_PER_PAGE)
    @tree = tree
    @viewer = viewer
    @page = [ page.to_i, 1 ].max
    @per_page = [ [ per_page.to_i, 1 ].max, 100 ].min
  end

  def perform
    summaries = daily_summaries.limit(DAILY_SUMMARIES).to_a
    # Подія — пара «мить, запис»: сам запис складаємо, лише коли вона потрапила на сторінку.
    events = insight_events(summaries) + alert_events + maintenance_events
    events.sort_by!(&:first).reverse!

    # Manual Pagy для масиву (без DB-запитів на весь масив). Зсув — його ж: сторінку за кінцем він веде на порожній хвіст.
    pagy = Pagy::Offset.new(count: events.size, page: @page, limit: @per_page)

    { entries: events[pagy.offset, @per_page].map { |_moment, entry| entry.call }, pagy: pagy,
      older_not_shown: older_than(summaries) }
  end

  private

  # Стеля — твердження: мовчки обрізане читається «доти звітів не було» [UI.4]. COUNT — лише впершись у неї: нижче
  # показане й ціле рівні за побудовою.
  def older_than(summaries)
    summaries.size == DAILY_SUMMARIES ? daily_summaries.count - DAILY_SUMMARIES : 0
  end

  # --- AiInsight entries ---
  # ⚖️ [E.64 (Б)] Доба без виміру стресу запису не дістає: `nil` тут — «не виміряно», а
  # гілка `else` нижче друкує «глибокий гомеостаз», тобто твердження, якого ніхто не
  # робив. Фрод-запис від стресу не залежить і лишається.
  def daily_summaries
    @tree.ai_insights
         .daily_health_summary
         .where("fraud_detected OR stress_index IS NOT NULL")
         .order(target_date: :desc)
  end

  def insight_events(summaries)
    summaries.map { |insight| [ insight.target_date.to_time, -> { format_insight(insight) } ] }
  end

  def format_insight(insight)
    if insight.fraud_detected?
      Entry.new(
        date: insight.target_date.to_time,
        event_type: :fraud,
        icon: "⚠",
        title: TreeChronicle::TextFormatter.fraud_title,
        description: TreeChronicle::TextFormatter.fraud_description(insight),
        severity: :critical,
        source_type: "AiInsight",
        source_id: insight.id
      )
    elsif insight.stress_index.present? && insight.stress_index >= BigDecimal("0.3")
      Entry.new(
        date: insight.target_date.to_time,
        event_type: :stress,
        icon: "△",
        title: TreeChronicle::TextFormatter.stress_title,
        description: TreeChronicle::TextFormatter.stress_description(insight),
        # ⛔ [SLASH-1] `0.8` тут — UI-шкала картки дерева, свідомо літерал: адмін-порога
        # стресу, на який його можна було б «дротувати», немає (поріг вироку пішов зі
        # слешингом, зріз W2 2026-12-03), а грошовий важіль не сміє керувати тим, що
        # бачить власник.
        severity: insight.stress_index >= BigDecimal("0.8") ? :critical : :warning,
        source_type: "AiInsight",
        source_id: insight.id
      )
    else
      Entry.new(
        date: insight.target_date.to_time,
        event_type: :homeostasis,
        icon: "◉",
        title: TreeChronicle::TextFormatter.homeostasis_title,
        description: TreeChronicle::TextFormatter.homeostasis_description(insight),
        severity: :stable,
        source_type: "AiInsight",
        source_id: insight.id
      )
    end
  end

  # --- EwsAlert entries ---
  def alert_events
    @tree.ews_alerts.latest_first.flat_map do |alert|
      moment = alert.occurred_at
      events = [ [ moment, -> { alert_entry(alert, moment, TreeChronicle::TextFormatter.alert_description(alert)) } ] ]

      # Новий вогонь переписав рядок старої тривоги: від першого лишився тільки його час, без температури.
      if alert.announced_at != alert.created_at
        events << [ alert.created_at,
                    -> { alert_entry(alert, alert.created_at, TreeChronicle::TextFormatter.template("alert.fallback_description")) } ]
      end

      # `resolved_at` повернення зняло, тож обидві миті памʼятає лише журнал тривоги.
      alert.withdrawn_closings.each do |closing, withdrawal|
        closed_at, back_at = [ closing, withdrawal ].map { |entry| Time.zone.iso8601(entry["at"]) }
        events << [ closed_at, -> { recovery_entry(alert, closed_at, [ closing ]) } ]
        events << [ back_at, -> { alert_entry(alert, back_at, alert.resolution_text(withdrawal, viewer: @viewer)) } ]
      end

      if alert.status_resolved? && alert.resolved_at
        events << [ alert.resolved_at, -> { recovery_entry(alert, alert.resolved_at, alert.standing_closing_log) } ]
      end
      events
    end
  end

  def recovery_entry(alert, closed_at, log)
    Entry.new(
      date: at_site(closed_at),
      event_type: :recovery,
      icon: "✓",
      title: TreeChronicle::TextFormatter.recovery_title,
      description: TreeChronicle::TextFormatter.recovery_description(alert, viewer: @viewer, closed_at: closed_at, log: log),
      severity: :stable,
      source_type: "EwsAlert",
      source_id: alert.id
    )
  end

  def alert_entry(alert, moment, description)
    Entry.new(
      date: at_site(moment),
      event_type: :alert,
      icon: TreeChronicle::TextFormatter.alert_icon(alert.alert_type),
      title: TreeChronicle::TextFormatter.alert_title(alert),
      description: description,
      severity: chronicle_severity(alert),
      source_type: "EwsAlert",
      source_id: alert.id
    )
  end

  # --- MaintenanceRecord entries ---
  def maintenance_events
    @tree.maintenance_records.includes(:user).order(performed_at: :desc, id: :desc)
         .map { |record| [ record.performed_at, -> { format_maintenance(record) } ] }
  end

  # [SEC.37] Дата події — у зоні ділянки дерева (порядок хроніки не міняється: момент той
  # самий); інсайти лишаються на UTC-добі агрегатора [ARCH.100] — у кожного запису своя семантика.
  def at_site(moment) = moment&.in_time_zone(@tree.cluster&.time_zone || "UTC")

  def format_maintenance(record)
    Entry.new(
      # Кому людину не названо, тому й година чужої роботи ні до чого: JSON не точніший за сторінку дерева [SEC.36 · SEC.18].
      date: @viewer&.forest_commander? ? at_site(record.performed_at) : at_site(record.performed_at)&.to_date,
      event_type: :maintenance,
      icon: "⚙",
      title: TreeChronicle::TextFormatter.maintenance_title(record),
      description: TreeChronicle::TextFormatter.maintenance_description(record, viewer: @viewer),
      severity: :info,
      source_type: "MaintenanceRecord",
      source_id: record.id
    )
  end

  # Хроніка веде ВЛАСНИЙ словник тяжкості (`:stable`/`:info`/`:warning`/
  # `:critical`) — його розуміє `Trees::Chronicle`. `EwsAlert#severity` веде
  # інший (`:low`/`:medium`/`:critical`), і сирий `to_sym` вливав чужі
  # значення просто так: `:medium` і `:low` не збігались із жодною гілкою
  # й діставали ту саму дефолтну зелень, що й `:stable`, — тобто тривога
  # середньої тяжкості малювалась як «усе гаразд». Перекладаємо на межі,
  # де обидва словники ще видно, а не в CSS-хелпері, який їх не знає.
  ALERT_SEVERITY_TO_CHRONICLE = { "low" => :info, "medium" => :warning, "critical" => :critical }.freeze

  def chronicle_severity(alert)
    ALERT_SEVERITY_TO_CHRONICLE.fetch(alert.severity.to_s, :warning)
  end
end
