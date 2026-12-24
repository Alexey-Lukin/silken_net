# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Api
  module V1
    class ClustersController < BaseController
      # Дозволяємо перегляд усім автентифікованим користувачам
      # (лише кластери організації запиту — `acting_organization!`; рольового
      # розрізнення полів тут немає)

      # Стелі сторінки кластера. Екран їх оголошує [UI.4]: мовчки обрізане читається як повне.
      GATEWAY_LIMIT = 50
      ALERT_LIMIT = 5

      # --- СПИСОК СЕКТОРІВ (The Map View / Dashboard Grid) ---
      # GET /clusters
      def index
        # Скоупимо до організації поточного користувача (Security Scope)
        # active_threats? використовує EXISTS з composite index — includes не потрібен.
        # health_index та active_trees_count — денормалізовані колонки на clusters.
        @pagy, @clusters = pagy(acting_organization!.clusters.alphabetical)

        respond_to do |format|
          # 1. API Response (Mobile / Externals)
          format.json do
            render json: {
              data: ClusterBlueprint.render_as_hash(@clusters, view: :index),
              pagy: pagy_metadata(@pagy)
            }
          end

          # 2. Dashboard Response (Phlex + Hotwire)
          format.html do
            render_dashboard(
              title: I18n.t("clusters.index_title"),
              component: Clusters::Grid.new(
                clusters: @clusters, pagy: @pagy,
                heard_ids: Cluster.heard.where(id: @clusters.map(&:id)).ids
              )
            )
          end
        end
      end

      # --- ДЕТАЛІ СЕКТОРА (The Deep Dive / Sector Matrix) ---
      # GET /clusters/:id
      def show
        @cluster = acting_organization!.clusters.find(params[:id])

        respond_to do |format|
          # 1. API Response
          format.json do
            render json: ClusterBlueprint.render_as_hash(@cluster, view: :show)
          end

          # 2. Dashboard Response
          format.html do
            # [UI.3] `.to_a` — це виконання канон-правила `04_04 §6`, а не мікро-
            # оптимізація: незавантажена relation НЕ Є «попередньо завантаженою в
            # контролері», і компонент платить ЗА КОЖНУ ідіому окремо. Виміряно на
            # цій сторінці: `@gateways` коштували ТРИ запити (`.size` → підзапит
            # COUNT, `.any?` → SELECT 1, `.each` → сам SELECT), `@recent_alerts` —
            # два. 🔴 Найпідступніша тут `.size`: її радять як безкоштовну заміну
            # `.count`, і вона такою Є — але лише на ЗАВАНТАЖЕНІЙ колекції, а цю
            # умову з місця виклику не видно.
            @gateways, gateways_total = shown_and_total(@cluster.gateways.order(:uid), GATEWAY_LIMIT)
            # Спершу критичні: за самим часом стеля ховала пожежу за пʼятьма свіжішими дрібними збоями.
            @recent_alerts, alerts_total =
              shown_and_total(@cluster.ews_alerts.unresolved.order(severity: :desc).latest_first, ALERT_LIMIT)
            # [ARCH.84] Підстава під `health_index`: на скількох деревах стоїть це число. Беремо
            # ОСТАННІЙ добовий інсайт — з нього колонку й пораховано. Доби звіту (`reporting_date`)
            # тут не питаємо: вона змінюється опівночі UTC, а колонку перепише лише нічний прохід,
            # тож доти під учорашнім числом зникав би підпис «виміряно 1 з 5». Замовклому кластеру
            # старого підпису це не дає: сторінка ховає пару, коли `health_index` порожній.
            @health_insight = @cluster.ai_insights.daily_health_summary.order(target_date: :desc).first
            render_dashboard(
              title: I18n.t("clusters.show_title", name: @cluster.name),
              component: Clusters::Show.new(
                cluster: @cluster,
                gateways: @gateways,
                gateways_total: gateways_total,
                recent_alerts: @recent_alerts,
                alerts_total: alerts_total,
                health_measured: @health_insight&.measured_trees,
                health_total: @health_insight&.total_trees,
                heard: Cluster.heard.exists?(@cluster.id),
                current_user: current_user
              )
            )
          end
        end
      end

      private

      # COUNT — лише впершись у стелю: нижче неї показане й ціле рівні за побудовою.
      def shown_and_total(records, limit)
        shown = records.limit(limit).to_a
        [ shown, shown.size < limit ? shown.size : records.count ]
      end
    end
  end
end
