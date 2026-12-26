# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Api
  module V1
    class TreesController < BaseController
      # --- ШЕРЕНГА СОЛДАТІВ (Sector Grid) ---
      # GET /clusters/:cluster_id/trees
      def index
        @cluster = acting_organization!.clusters.find(params[:cluster_id])
        @pagy, @trees = pagy(
          # [UI.3] `:unresolved_ews_alerts` — під `Trees::Index#tree_status_led`,
          # який кличе `under_threat?` НА КОЖЕН рядок: без прелоаду це один EXISTS
          # на дерево, тобто ціла Pagy-сторінка зайвих запитів.
          @cluster.trees
                  .includes(:tree_family, :hardware_key, :unresolved_ews_alerts)
                  .order(did: :asc)
        )

        respond_to do |format|
          format.json do
            render json: {
              data: TreeBlueprint.render_as_hash(@trees, view: :index),
              pagy: { page: @pagy.page, limit: @pagy.limit, count: @pagy.count, pages: @pagy.last }
            }
          end
          format.html do
            render_dashboard(
              title: I18n.t("trees.index_title", name: @cluster.name),
              component: Trees::Index.new(cluster: @cluster, trees: @trees, pagy: @pagy)
            )
          end
        end
      end

      # --- ПАСПОРТ СОЛДАТА (Deep Audit) ---
      # GET /trees/:id
      def show
        @tree = acting_organization!.trees
                  .includes(:tree_family, :hardware_key, :cluster)
                  .find(params[:id])
        # [PERF.1] Дім формули — `Tree#latest_telemetry_log`, і доти цей рядок був її
        # рукописною копією: метод існував із коментарем «використовувати тільки в show»,
        # а `show` писав його тіло сам. Дублікат ховався не другим ВИКЛИКОМ, а другим
        # ВИВОДОМ, тож греп за іменем методу показував сироту (backend #48).
        @latest_log = @tree.latest_telemetry_log
        # Сім ОСТАННІХ діб: без ORDER `limit` віддавав довільні рядки.
        @insights = @tree.ai_insights.daily_health_summary.order(target_date: :desc).limit(7)

        respond_to do |format|
          format.json do
            render json: {
              tree: TreeBlueprint.render_as_hash(@tree, view: :show),
              telemetry: {
                # [ARCH.84] ⛔ Не повертати `|| 0`: `z` — координата атрактора
                # Лоренца, а `CRITICAL_Z_MIN` = 2.0, тож нуль читається як статус
                # `stress`, а не «немає даних». Три сусідні поля були чесні
                # весь час — розходився лише цей.
                z_value: @latest_log&.z_value,
                temperature: @latest_log&.temperature_c,
                voltage: @latest_log&.voltage_mv,
                last_sync: @latest_log&.created_at
              },
              # [SEC.36 ⚖️ 2026-09-07] Доти йшла СИРА реляція — сім рядків × 19 колонок,
              # включно з `fraud_detected`, якого HTML не має взагалі. Стеля переліку
              # оголошена в шапці блупринта; ⛔ не повертати сюди `@insights` голими.
              insights: AiInsightBlueprint.render_as_hash(@insights)
            }
          end
          format.html do
            @maintenance_records, maintenance_total =
              shown_and_total(@tree.maintenance_records.includes(:user).order(performed_at: :desc), 20)
            render_dashboard(
              title: I18n.t("trees.show_title", did: @tree.did),
              component: Trees::Show.new(
                tree: @tree,
                latest_log: @latest_log,
                active_alerts: @tree.unresolved_ews_alerts.order(severity: :desc).latest_first.to_a,
                maintenance_history: @maintenance_records,
                maintenance_total: maintenance_total,
                current_user: current_user
              )
            )
          end
        end
      end
      # --- ЦИФРОВИЙ ЖИТТЄПИС (Tree Chronicle) ---
      # GET /trees/:id/chronicle
      # HTML: Turbo Frame для lazy-loading у Trees::Show
      # JSON: Масив хронологічних подій
      def chronicle
        @tree = acting_organization!.trees.find(params[:id])
        result = TreeChronicleService.call(tree: @tree, viewer: current_user, page: text_param(:page).presence, per_page: 20)

        respond_to do |format|
          format.json do
            render json: {
              data: result[:entries].map { |e| chronicle_entry_hash(e) },
              pagy: { page: result[:pagy].page, limit: result[:pagy].limit,
                      count: result[:pagy].count, pages: result[:pagy].last },
              older_not_shown: result[:older_not_shown]
            }
          end
          format.html do
            render Trees::Chronicle.new(
              tree: @tree,
              entries: result[:entries],
              pagy: result[:pagy],
              older_not_shown: result[:older_not_shown]
            ), layout: false
          end
        end
      end

      private

      def chronicle_entry_hash(entry)
        {
          date: entry.date&.iso8601,
          event_type: entry.event_type,
          icon: entry.icon,
          title: entry.title,
          description: entry.description,
          severity: entry.severity,
          source_type: entry.source_type,
          source_id: entry.source_id
        }
      end
    end
  end
end
