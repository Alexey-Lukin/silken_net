# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Api
  module V1
    class ReportsController < BaseController
      # GET /reports
      # Зведена інформація для організації-замовника.
      # ⊕ [ARCH.123] Звіт `financial_summary` (JSON · CSV · PDF) знято разом із договором NaaS
      # («П4 — договір NaaS» Р1, ⚖️ founder 2026-12-20): він складався лише з договірних рядків
      # (`total_contracted` · `active_contracts` · `total_contracts`), тож без договору був би
      # порожнім. З ним пішли список `available_reports`, CSV-концерн і PDF-генератор — інших
      # споживачів у них не було.
      def index
        org = acting_organization!

        # [ARCH.84] Одне читання покриття на обидві гілки формату — і скаляр, і підстава
        # під ним. Ключ відповіді `health_score` буває `null`: не виміряно, ⊥ виміряний 0.0.
        health = org.health_coverage

        @summary = {
          monitored_trees: org.cached_trees_count,
          total_clusters: org.total_clusters,
          health_score: health.average,
          clusters_measured: health.measured,
          clusters_total: health.total,
          under_threat: org.under_threat?,
          clusters_heard: org.clusters.heard.count
        }

        respond_to do |format|
          format.json do
            render json: {
              organization: org.name,
              generated_at: Time.current.iso8601,
              summary: @summary
            }
          end
          format.html do
            render_dashboard(
              title: I18n.t("reports.index_title"),
              component: Reports::Index.new(organization: org, summary: @summary)
            )
          end
        end
      end
    end
  end
end
