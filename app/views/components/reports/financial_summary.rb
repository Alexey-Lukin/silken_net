# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Reports
  class FinancialSummary < ApplicationComponent
    def initialize(organization:, data:)
      @organization = organization
      @data = data
    end

    def view_template
      div(class: "space-y-8") do
        header_section
        render_metrics
        render_footer
      end
    end

    private

    def header_section
      div(class: "p-8 border border-gaia-border bg-gaia-surface shadow-2xl relative overflow-hidden") do
        div(class: "absolute top-0 right-0 p-4 text-[60px] font-bold text-emerald-900/5 select-none", aria_hidden: "true") { t(".decoration") }
        div do
          p(class: "text-tiny uppercase tracking-[0.4em] text-gaia-text-muted mb-2") { t(".title") }
          h2(class: "text-3xl font-extralight tracking-tighter text-gaia-text-strong") { @organization.name }
          p(class: "text-tiny font-mono text-gaia-text-muted mt-2") { t(".generated", at: Time.current.strftime("%d.%m.%Y %H:%M UTC")) }
        end
      end
    end

    def render_metrics
      div(class: "grid grid-cols-1 md:grid-cols-3 gap-6") do
        render Views::Shared::UI::StatCard.new(label: t(".metrics.total_invested"), value: @data[:total_contracted], sub: t(".metrics.total_invested_sub"))
        render Views::Shared::UI::StatCard.new(label: t(".metrics.active_contracts"), value: @data[:active_contracts], sub: t(".metrics.active_contracts_sub"))
        render Views::Shared::UI::StatCard.new(label: t(".metrics.total_contracts"), value: @data[:total_contracts], sub: t(".metrics.total_contracts_sub"))
      end
    end

    def render_footer
      div(class: "text-mini text-gaia-text-muted text-right mt-2 font-mono") do
        t(".footer", at: Time.current.strftime("%Y-%m-%d %H:%M:%S UTC"), org: @organization.name)
      end
    end
  end
end
