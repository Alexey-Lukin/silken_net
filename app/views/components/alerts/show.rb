# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Alerts
  # [ARCH.31] Сторінка однієї тривоги: рядок телеметрії + SOP-панель реагування.
  #
  # Операційна половина SOP — НАША (присуд founder 2026-08-20): кроки, що їх
  # forester виконує в застосунку (acknowledge → звірка незалежного свідка →
  # Field-Audit), нікого не чекають. Доменна тактика (гасіння, правова
  # компетентність ЦЗ) постачальника не має (`00_07` ARCH.31) — її секція
  # чесно каже, що платформа її не постачає і чому, а не мовчить і не
  # вигадує: плейсхолдер і є оголошенням межі.
  #
  # Обгортка table тут несуча, не косметика: `Alerts::Row` — це `<tr>`, і доти
  # show-сторінка рендерила його ГОЛИМ (tr поза table — невалідний DOM, який
  # браузер тихо викидає з дерева). Заголовки дзеркалять `Alerts::Index`.
  class Show < ApplicationComponent
    # Операційні кроки платформи — порядок несе сенс (ol), ключі локалізовані.
    # `acknowledge` — узяти на себе (`claim!`), НЕ закрити: закрита першим кроком тривога
    # знімала б єдиний рядок про інцидент, який триває.
    # Дім кроків тут, поки їх читає одна сторінка; третій читач => константа моделі.
    SOP_STEPS = %i[acknowledge verify field_audit].freeze

    def initialize(alert:, organization: nil, current_user: nil, named_gateway: nil)
      @alert = alert
      @organization = organization
      @current_user = current_user
      @named_gateway = named_gateway
    end

    def view_template
      # Закрив чи взяв колега — сторінка перечитує себе, як і список: інакше вона далі пропонувала б обидві дії.
      turbo_stream_from TurboStreams::Name.org(:alerts, @organization), catch_up: true if @organization

      div(class: "space-y-8") do
        alert_table
        reopening_note if @alert.withdrawn_closing
        location_panel
        closing_panel if @alert.status_resolved?
        assignment_panel if @alert.status_active? || @alert.assignee
        sop_panel
      end
    end

    private

    # Куди їхати. Точку й підпис дає та сама модель, що й листу: центр ділянки за місце вузла не видаємо.
    def location_panel
      section(aria_labelledby: "location-heading",
              class: "border border-gaia-border bg-gaia-surface p-6 space-y-3") do
        h3(id: "location-heading", class: "text-tiny uppercase tracking-widest text-gaia-text-muted") { t(".location.title") }

        div(class: "space-y-2 text-compact font-mono text-gaia-text") do
          location_row(t(".location.sector")) { inline_link(cluster_path(@alert.cluster), @alert.cluster.name) }
          if @alert.tree
            location_row(t(".location.node")) { inline_link(tree_path(@alert.tree), @alert.tree.did) }
          elsif @named_gateway
            location_row(t(".location.node")) { inline_link(gateway_path(@named_gateway), @named_gateway.uid) }
          end
          location_point
        end
      end
    end

    # [SEC.36] До пристрою їдуть, тож йому потрібен метр; центр ділянки в чужий домен їде з тими самими чотирма
    # знаками, що й зі сторінки сектора (⚖️ 2026-10-24).
    def location_point
      device = @alert.located_device
      point = @alert.coordinates&.map { |degrees| degrees.round(device ? 5 : 4) }
      return p(class: "text-gaia-text-muted") { t(".location.unknown") } unless point

      location_row(device ? t(".location.coordinates") : t(".location.sector_centre")) { plain point.join(", ") }
      a(
        href: "https://www.google.com/maps?q=#{point.join(",")}",
        target: "_blank", rel: "noopener noreferrer", class: cta_classes
      ) { t(".location.open_map") }
    end

    def location_row(label, &)
      p do
        span(class: "text-gaia-text-muted") { "#{label}: " }
        span(&)
      end
    end

    def inline_link(href, label)
      a(href: href, class: "text-gaia-primary-strong underline underline-offset-4 hover:text-gaia-text-strong transition-colors " \
                           "focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-gaia-primary-strong") { label }
    end

    # Черговий бачив «Закрито», а та сама тривога знову в списку, зі старим часом. Слова — останній рядок журналу; чи це ще
    # новина, судить те саме правило, що й у листі.
    def reopening_note
      p(class: "border border-gaia-border bg-gaia-surface p-6 text-compact text-gaia-text") { @alert.resolution_texts(viewer: @current_user).last }
    end

    # Хто, коли й чому закрив. Протокол нижче обіцяє, що закриття це записує, — а прочитати запис мусить бути де:
    # помилково закриту пожежу бачить лише той, хто відкриє цю сторінку. Закрив її запис обслуговування — сторінка веде
    # до нього; двері за роллю, бо нижчій вони вели б у 403 [UI.6].
    def closing_panel
      record_id = @alert.closing_record_id

      section(aria_labelledby: "closing-heading",
              class: "border border-gaia-border bg-gaia-surface p-6 space-y-3") do
        h3(id: "closing-heading", class: "text-tiny uppercase tracking-widest text-gaia-text-muted") { t(".closing.title") }

        p(class: "text-compact") do
          person_at(closer_name(record_id), moment_label(@alert.resolved_at, zone: @alert.cluster&.time_zone))
        end
        @alert.resolution_texts(viewer: @current_user).each { |text| p(class: "text-compact text-gaia-text") { text } }
        if record_id && @current_user&.forest_commander?
          a(href: maintenance_record_path(record_id), class: cta_classes) { t("maintenance.show_title", id: record_id) }
        end
      end
    end

    # Без імені закриває система — крім запису, який правив ще хтось: хто з людей вписав тривогу, він не памʼятає.
    def closer_name(record_id)
      @alert.resolver || record_id ? person_name(@alert.resolver) : t(".closing.system")
    end

    # [E.20] «Хто зараз на гачку» — інша роль, ніж «хто закрив» вище: Field-Audit потребує саме адресата.
    def assignment_panel
      section(aria_labelledby: "assignment-heading",
              class: "border border-gaia-border bg-gaia-surface p-6 space-y-3") do
        h3(id: "assignment-heading", class: "text-tiny uppercase tracking-widest text-gaia-text-muted") do
          t(".assignment.title")
        end

        p(class: "text-compact") { assignment_line }
        assignment_action
      end
    end

    def assignment_line
      if @alert.assignee.blank?
        span(class: "text-gaia-text-muted") { t(".assignment.unassigned") }
        return
      end

      # Без гарда на `assigned_at` свідомо: пару (виконавець, час) пише ОДНА
      # операція (`claim!`), тож захисна гілка тут була б мертвим кодом із
      # виглядом обачності — її й спіймала гілкова підлога покриття.
      person_at(person_name(@alert.assignee),
                t(".assignment.since", at: moment_label(@alert.assigned_at, zone: @alert.cluster&.time_zone)))
    end

    def person_at(name, moment)
      span(class: "text-gaia-text-strong font-bold") { name }
      span(class: "text-mini text-gaia-text-muted ml-2") { moment }
    end

    # ⚖️ [SEC.18, founder 2026-12-26] Хто в лісі не працює, бачить, що тривогу ведуть і закрили, а не хто саме.
    def person_name(user)
      return User.role_label(:forester) unless @current_user&.forest_commander?

      user&.name_for(@alert.cluster&.organization_id) || t("trees.chronicle.templates.maintenance.unknown_technician")
    end

    # [UI.6] Обидві дії стоять за `authorize_forester!`, тож нижчій ролі кнопки не
    # показуємо — інакше вона обіцяла б дію, якої актор не має, і вмирала б у 403.
    # 🔴 Право ВІДПУСТИТИ ширше за право взяти (виконавець АБО admin+) — це
    # дзеркало `EwsAlert#release!`, і розходження тут дало б кнопку-обманку.
    def assignment_action
      return unless @current_user&.forest_commander?
      return unless @alert.status_active?

      if @alert.assigned_to_id.blank?
        assignment_button(:claim, claim_alert_path(@alert))
      elsif @alert.assigned_to_id == @current_user.id || @current_user.admin_or_above?
        assignment_button(:release, release_alert_path(@alert))
      end
    end

    def assignment_button(kind, path)
      # [UI.20] Імʼя — видимий текст (WCAG 2.5.3); номер тривоги — sr-only, не `aria-label`.
      button_to(
        path,
        method: :patch,
        class: tokens(
          "text-mini uppercase tracking-widest px-3 py-1",
          "text-gaia-primary-strong border border-gaia-border-strong",
          "hover:text-gaia-text-strong transition-colors",
          "focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-gaia-primary-strong"
        )
      ) do
        plain t(".assignment.#{kind}")
        span(class: "sr-only") { " #{@alert.id}" }
      end
    end

    def alert_table
      div(class: "border border-gaia-border bg-gaia-surface w-full") do
        table(class: "gaia-responsive-table w-full text-left border-collapse", role: "table") do
          thead(class: "bg-gaia-surface-sunken text-gaia-text-subtle uppercase text-mini tracking-widest") do
            tr do
              %w[severity alert_type source message timestamp].each do |col|
                th(scope: "col", class: "p-4") { t("alerts.table.#{col}") }
              end
              th(scope: "col", class: "p-4 text-right") { t("alerts.table.command") }
            end
          end
          tbody do
            render Alerts::Row.new(alert: @alert, current_user: @current_user,
                                   tree_href: (tree_path(@alert.tree) if @alert.tree))
          end
        end
      end
    end

    def sop_panel
      section(aria_labelledby: "sop-heading", class: "border border-gaia-border bg-gaia-surface p-6 space-y-6") do
        h3(id: "sop-heading", class: "text-tiny uppercase tracking-widest text-gaia-text-muted") do
          t(".sop.title")
        end

        ol(class: "space-y-4 list-decimal list-inside") do
          SOP_STEPS.each do |step|
            li(class: "text-compact text-gaia-text") do
              span(class: "font-bold text-gaia-text-strong") { t(".sop.steps.#{step}.title") }
              p(class: "text-mini text-gaia-text-muted mt-1 ml-5") { t(".sop.steps.#{step}.body") }
              field_audit_cta if step == :field_audit
            end
          end
        end

        domain_placeholder
      end
    end

    # [E.20] Крок SOP був ТУПИКОМ: `maintenance_records#new` уже читає
    # `ews_alert_id`, тобто зчеплення існувало в контролері, а пускача в UI не
    # було — оператор мусив піти в інший розділ і згадати номер тривоги руками.
    # Саме через це `EwsAlert.escalate_field_audit!` мав дванадцять продюсерів і
    # жодного споживача, що призначає чи виконує.
    #
    # [UI.6] Гейт той самий, що в `Alerts::Row#action_button`, і з тієї ж
    # підстави: ВЕСЬ `MaintenanceRecordsController` стоїть за
    # `authorize_forester!`, тож нижчій ролі посилання вело б у 403 — показувати
    # його означало б обіцяти дію, якої актор не має.
    def field_audit_cta
      return unless @current_user&.forest_commander?

      div(class: "mt-2 ml-5") do
        a(href: new_maintenance_record_path(**field_audit_query), class: cta_classes) do
          t(".sop.steps.field_audit.cta")
        end
      end
    end

    # Ціль прокидаємо ЛИШЕ коли тривога її називає: дерево або шлюз (`uid`). Без неї форма відкривалась на
    # типі «Дерево», а такого запису модель не прийме — тривога про шлюз закривається лише записом про нього.
    # Решта кластерних (blackout) єдиного `maintainable` не має, і підставлений сюди id зробив би запис про
    # НЕ ТОЙ об'єкт; `maintainable_type` контролер дефолтить на "Tree" сам, тож без цілі не шлемо й тип.
    def field_audit_query
      type, id = if @alert.tree_id then [ "Tree", @alert.tree_id ]
      elsif @named_gateway then [ "Gateway", @named_gateway.id ]
      end

      { ews_alert_id: @alert.id, maintainable_type: type, maintainable_id: id }.compact
    end

    def cta_classes
      tokens(
        "inline-block text-mini uppercase tracking-widest px-3 py-1",
        "text-gaia-primary-strong border border-gaia-border-strong",
        "hover:text-gaia-text-strong transition-colors",
        "focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-gaia-primary-strong"
      )
    end

    # Чесний порожній стан: тексту для типу ще немає, і названо джерело, з якого
    # його виведуть (ARCH.31) — порожнеча мусить мати голос і причину (ARCH.103).
    def domain_placeholder
      div(class: "pt-4 border-t border-gaia-border") do
        h4(class: "text-mini uppercase tracking-widest text-gaia-text-muted") { t(".sop.domain.title") }
        p(class: "text-mini text-gaia-text-subtle italic mt-2") { t(".sop.domain.pending") }
      end
    end
  end
end
