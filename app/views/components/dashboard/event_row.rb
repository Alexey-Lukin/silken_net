# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Dashboard
  class EventRow < ApplicationComponent
    # Мить ПОДІЇ, не народження рядка: новий вогонь живе в рядку старої тривоги, а візит записують і через тиждень.
    # За нею ж контролер сортує стрічку.
    def self.moment_of(event)
      case event
      when EwsAlert then event.occurred_at
      when MaintenanceRecord then event.performed_at
      else event.created_at
      end
    end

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
      when EwsAlert then t(".threat", type: TreeChronicle::TextFormatter.alert_title(@event), cluster: @event.cluster&.name || t(".unknown_cluster"))
      when MaintenanceRecord then t(".maintenance", action: @event.action_type_label, user: @event.user&.first_name || t(".system_user"))
      else t(".system_pulse")
      end
    end

    def event_color
      case @event
      when EwsAlert then "text-status-danger-accent"
      when MaintenanceRecord then "text-status-warning-text"
      else "text-gaia-text-subtle"
      end
    end

    def time_ago_text
      render Views::Shared::UI::RelativeTime.new(datetime: self.class.moment_of(@event))
    end
  end
end
