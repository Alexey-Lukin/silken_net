# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Dashboard
  class EventRow < ApplicationComponent
    def initialize(event:)
      @event = event
    end

    def view_template
      div(class: "flex items-start gap-4 border-l border-gaia-border pl-4 py-1") do
        div(class: "flex flex-col flex-1 font-mono text-tiny") do
          span(class: "text-gaia-text-subtle text-micro mb-1") { time_ago_text }
          span(class: tokens("leading-relaxed", event_color)) { event_summary }
        end
      end
    end

    private

    def event_summary
      case @event
      # Сире значення enum'а, інтерпольоване в ПЕРЕКЛАДЕНЕ речення, — гірший
      # різновид промаху: фраза виглядає локалізованою, а всередині англійський
      # токен. Мітку бере той самий TextFormatter, що й `Alerts::Row`.
      when EwsAlert
        alert = { type: TreeChronicle::TextFormatter.alert_title(@event), cluster: @event.cluster&.name || t(".unknown_cluster") }
        @event.status_active? ? t(".threat", **alert) : t(".threat_closed", **alert)
      # Без імені — стертий акаунт, і робота лишається людини, не «Системи». ⛔ Не `full_name`: він падає на адресу, а
      # автор буває з чужої організації (скіл `backend` #27).
      when MaintenanceRecord
        t(".maintenance", action: @event.action_type_label,
                          user: @event.user.first_name || t("trees.chronicle.templates.maintenance.unknown_technician"))
      else t(".system_pulse")
      end
    end

    def event_color
      case @event
      when EwsAlert then @event.status_active? ? "text-status-danger-accent" : "text-gaia-text-muted"
      when MaintenanceRecord then "text-status-warning-text"
      else "text-gaia-text-subtle"
      end
    end

    def time_ago_text
      render Views::Shared::UI::RelativeTime.new(datetime: moment)
    end

    # Мить ПОДІЇ, не народження рядка: новий вогонь живе в рядку старої тривоги, а візит записують і через тиждень.
    def moment
      case @event
      when EwsAlert then @event.occurred_at
      when MaintenanceRecord then @event.performed_at
      else @event.created_at
      end
    end
  end
end
