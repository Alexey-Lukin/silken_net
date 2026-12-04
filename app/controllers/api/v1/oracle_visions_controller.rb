# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Api
  module V1
    class OracleVisionsController < BaseController
      before_action :authorize_forester!

      # GET /oracle_visions
      def index
        org = acting_organization!

        # Використовуємо upcoming для прогнозів, оскільки strategic_forecasts може бути відсутнім.
        # [SCOPE FIX]: Раніше повертали глобальні AiInsight — користувач з org A бачив
        # прогнози для org B. Саме правило належності живе на моделі
        # (`AiInsight.for_organization` — три гілки поліморфного `analyzable`), бо
        # [SEC.26] дало йому другого споживача поза цим контролером.
        @visions = AiInsight.for_organization(org).upcoming.order(target_date: :asc).limit(10).to_a
        # ⊕ [DOC-T.131 · W1] Прогноз емісії SCC на 24 год (`emission_forecast` і його покриття;
        # знаменник — поріг емісії `TokenomicsEvaluatorWorker.emission_threshold`) знято разом із мінтом.

        respond_to do |format|
          format.json do
            render json: {
              # [SEC.36 ⚖️ 2026-09-07] Знайдено СВІПОМ ЗА ФОРМОЮ, не за іменем: ключ
              # віддавав сирі `AiInsight`, а стеля переліку виведена рівно з
              # `OracleVisions::ForecastCard` — тобто з компонента ЦЬОГО Ж екшена.
              # Дефектом було не «немає контракту», а те, що сайт його не взяв.
              visions: AiInsightBlueprint.render_as_hash(@visions)
            }
          end
          format.html do
            render_dashboard(
              title: I18n.t("oracle_visions.index_title"),
              component: OracleVisions::Index.new(visions: @visions)
            )
          end
        end
      end
    end
  end
end
