# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "csv"

module Api
  module V1
    class ReportsController < BaseController
      # [UI.7] Дім стрімінгу — спільний концерн: другий CSV-споживач (ledger
      # гаманця) зробив би приватну копію тут другим домом.
      include CsvStreamable

      # GET /reports
      # Список доступних звітів та зведена інформація для організації-замовника
      def index
        org = acting_organization!

        # [ARCH.84] Одне читання покриття на обидві гілки формату — і скаляр, і підстава
        # під ним. `health_score` тепер nullable: `null` = не виміряно, ⊥ виміряний 0.0.
        health = org.health_coverage

        @summary = {
          total_trees: org.cached_trees_count,
          total_clusters: org.total_clusters,
          health_score: health.average,
          clusters_measured: health.measured,
          clusters_total: health.total,
          total_contracted: org.total_contracted,
          under_threat: org.under_threat?
        }

        respond_to do |format|
          format.json do
            render json: {
              organization: org.name,
              generated_at: Time.current.iso8601,
              summary: @summary,
              available_reports: %w[financial_summary]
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

      # GET /reports/financial_summary
      # Фінансовий звіт організації-замовника
      def financial_summary
        org = acting_organization!

        # ⊕ [DOC-T.131 · W1] Розбивку грошових транзакцій за статусом (і звіт
        # `carbon_absorption` — бали гаманців під заголовком про вуглець) знято разом із
        # гаманцем і мінтом.
        # ⊕ [DOC-T.131 · W3] Рядок премії (`insurance_premiums_paid_usdc`) знято зрізом W3
        # 2026-12-02 (⚖️ «П4 — W3», Р2): звітна величина без руху грошей. Урок, який він
        # купив, — класова форма агрегату на поверхні орендаря друкує ЧУЖІ гроші як свої
        # (ARCH.90) — дійсний для кожного рядка цього звіту.
        @data = {
          total_contracted: org.total_contracted,
          active_contracts: org.naas_contracts.active.count,
          total_contracts: org.naas_contracts.count
        }

        respond_to do |format|
          format.json do
            render json: {
              report: "financial_summary",
              organization: org.name,
              generated_at: Time.current.iso8601,
              data: @data
            }
          end
          format.csv do
            stream_csv("financial_summary_#{org.id}_#{Date.current}.csv") do |yielder|
              generate_financial_csv_enum(org, @data).each { |row| yielder << row }
            end
          end
          format.pdf do
            send_data generate_financial_pdf(org, @data),
                      filename: "financial_summary_#{org.id}_#{Date.current}.pdf",
                      type: "application/pdf",
                      disposition: "inline"
          end
          format.html do
            render_dashboard(
              title: I18n.t("reports.financial_summary_title"),
              component: Reports::FinancialSummary.new(organization: org, data: @data)
            )
          end
        end
      end

      private

      def generate_financial_csv_enum(org, data)
        Enumerator.new do |yielder|
          yielder << CSV.generate_line([ "Financial Summary Report" ])
          yielder << CSV.generate_line([ "Organization", org.name ])
          yielder << CSV.generate_line([ "Generated At", Time.current.iso8601 ])
          yielder << CSV.generate_line([])
          yielder << CSV.generate_line(%w[Metric Value])
          yielder << CSV.generate_line([ "Total Contracted", data[:total_contracted] ])
          yielder << CSV.generate_line([ "Active Contracts", data[:active_contracts] ])
          yielder << CSV.generate_line([ "Total Contracts", data[:total_contracts] ])
        end
      end

      # --- PDF Generators (Prawn) ---
      # Prawn будує PDF в пам'яті (потребує повну структуру документа).
      # Для великих звітів (мільйони рядків) рекомендується генерувати PDF
      # у фоновому Sidekiq-воркері та зберігати результат в Active Storage,
      # а клієнту повертати URL для скачування.

      def generate_financial_pdf(org, data)
        Prawn::Document.new do |pdf|
          pdf.text "Financial Summary Report", size: 20, style: :bold
          pdf.move_down 10
          pdf.text "Organization: #{org.name}", size: 12
          pdf.text "Generated: #{Time.current.strftime('%d.%m.%Y %H:%M UTC')}", size: 10, color: "666666"
          pdf.move_down 20

          pdf.table(
            [
              [ "Metric", "Value" ],
              [ "Total Contracted", data[:total_contracted].to_s ],
              [ "Active Contracts", data[:active_contracts].to_s ],
              [ "Total Contracts", data[:total_contracts].to_s ]
            ],
            header: true,
            width: pdf.bounds.width,
            cell_style: { size: 10, padding: 8 }
          ) do |t|
            t.row(0).font_style = :bold
            t.row(0).background_color = SilkenNet::Brand::PRIMARY_PRAWN
            t.row(0).text_color = "ffffff"
          end
        end.render
      end
    end
  end
end
