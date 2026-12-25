# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module AuditLogs
  class Index < ApplicationComponent
    # `filters:` — активні фільтри запиту (`user_id` / `action_type`). Приймаються
    # ЯВНО, бо без них сторінка бреше двічі: пагінація губила б фільтр на другій
    # сторінці (тихо повертаючи повний журнал), а відфільтрована видача була б
    # візуально невідрізнима від повної — тобто порожній результат читався б як
    # «журнал аудиту порожній». [UI.7]
    def initialize(logs:, pagy:, filters: {})
      @logs    = logs
      @pagy    = pagy
      @filters = filters
    end

    def view_template
      div(class: "space-y-6") do
        header_section
        render Views::Shared::UI::FilterNotice.new(filters: @filters, clear_href: audit_logs_path)
        audit_table
        # `limit` — не фільтр, але від нього залежить, ЩО таке друга сторінка: з дефолтними
        # пʼятдесятьма замість десяти рядки 11–50 не потрапили б на жодну.
        render Views::Shared::UI::Pagination.new(
          pagy: @pagy,
          filters: @filters,
          url_helper: ->(**query) { audit_logs_path(**query, limit: @pagy.limit) }
        )
      end
    end

    private

    def header_section
      div(class: "flex justify-between items-end mb-4") do
        div do
          h3(class: "text-tiny uppercase tracking-[0.4em] text-gaia-text-muted") { t(".title") }
          p(class: "text-xs text-gaia-text-muted mt-1") { t(".subtitle") }
        end
        div(class: "text-right font-mono text-tiny text-gaia-text-subtle") do
          plain "#{t('.records')} "
          span(class: "text-gaia-primary-strong") { @pagy.count.to_s }
        end
      end
    end

    def audit_table
      div(class: "border border-gaia-border bg-gaia-surface w-full") do
        table(role: "table", class: "gaia-responsive-table w-full text-left font-mono text-compact") do
          thead(class: "bg-gaia-surface-sunken text-gaia-text-subtle uppercase text-mini tracking-widest") do
            tr do
              th(scope: "col", class: "p-4") { t(".columns.timestamp") }
              th(scope: "col", class: "p-4") { t(".columns.user") }
              th(scope: "col", class: "p-4") { t(".columns.action") }
              th(scope: "col", class: "p-4") { t(".columns.target") }
              th(scope: "col", class: "p-4 text-right") { t(".columns.details") }
            end
          end
          tbody(class: "divide-y divide-gaia-border") do
            if @logs.any?
              @logs.each { |log| render_log_row(log) }
            else
              render Views::Shared::UI::EmptyState.new(
                title: t(".empty_title"),
                icon: "👁️",
                colspan: 5
              )
            end
          end
        end
      end
    end

    def render_log_row(log)
      tr(class: "hover:bg-gaia-surface-sunken transition-colors") do
        td(class: "p-4 text-tiny text-gaia-text-muted", data_label: t(".columns.timestamp")) { moment_label(log.created_at, seconds: true) }
        td(class: "p-4 text-gaia-text", data_label: t(".columns.user")) { log.user&.full_name || t(".system_user") }
        td(class: "p-4", data_label: t(".columns.action")) do
          render Views::Shared::UI::ActionBadge.new(action: log.action, metadata: log.metadata)
        end
        td(class: "p-4 text-gaia-text-subtle", data_label: t(".columns.target")) do
          if log.auditable_type.present?
            plain [ "#{log.auditable_type} ##{log.auditable_id}", log.target_person_name ].compact.join(" · ")
          else
            span(class: "text-gaia-text italic") { "—" }
          end
        end
        td(class: "p-4 text-right") do
          a(href: audit_log_path(log), class: "text-gaia-primary-strong hover:text-gaia-text-strong transition-all text-mini uppercase tracking-widest focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-gaia-primary-strong", aria_label: t(".inspect_aria", id: log.id)) { t(".inspect") }
        end
      end
    end
  end
end
