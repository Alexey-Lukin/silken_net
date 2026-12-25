# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Reports
  class Index < ApplicationComponent
    def initialize(organization:, summary:)
      @organization = organization
      @summary = summary
    end

    def view_template
      div(class: "space-y-8") do
        header_section
        render_performance_hero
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
          plain "#{t('.organization')} "
          span(class: "text-gaia-primary-strong") { @organization.name }
        end
      end
    end

    def render_performance_hero
      div(class: "grid grid-cols-1 lg:grid-cols-2 gap-6") do
        render Views::Shared::UI::StatCard.new(label: t(".hero.biological_assets"), value: @summary[:monitored_trees], sub: t(".hero.biological_assets_sub"))
        # [ARCH.84] Доти сюди їхало сире значення, і на невиміряному фонді `StatCard`
        # друкував порожній вузол — а його `aria-label` ставав «Health Score: » і
        # замовкав, тобто незрячий діставав підпис без величини (виміряно рендером).
        render Views::Shared::UI::StatCard.new(
          label: t(".hero.health_score"),
          value: measured_percent(@summary[:health_score], precision: 1),
          sub: measurement_coverage(@summary[:clusters_measured], @summary[:clusters_total]) ||
            t(".hero.health_score_sub")
        )
      end
      div(class: "grid grid-cols-1 lg:grid-cols-2 gap-6 mt-6") do
        render Views::Shared::UI::StatCard.new(label: t(".hero.sectors"), value: @summary[:total_clusters], sub: t(".hero.sectors_sub"))
        render Views::Shared::UI::StatCard.new(label: t(".hero.threat_level"), value: threat_level, sub: threat_basis, danger: @summary[:under_threat])
      end
    end

    # Звіт іде замовникові, тож «критичних немає» каже лише про сектори, які чути: доти «чисто» діставав і фонд, що не
    # подав жодного сигналу.
    def threat_level
      return t(".hero.threat_active") if @summary[:under_threat]

      @summary[:clusters_heard].zero? ? t(".hero.threat_no_signal") : t(".hero.threat_none_critical")
    end

    def threat_basis
      heard, total = @summary.values_at(:clusters_heard, :total_clusters)
      t(".hero.sectors_heard", heard: heard, total: total) if heard.positive? && heard < total
    end
  end
end
