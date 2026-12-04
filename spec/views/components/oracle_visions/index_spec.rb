# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe OracleVisions::Index do
  # [TEST.12] Реальний незбережений `AiInsight`: `insight_type` мусить належати
  # enum'у (доти тут стояли «drought»/«frost_risk», яких модель не приймає), а
  # `target_date` — колонка `date`, не `Time`.
  def mock_insight(insight_type: "drought_probability", probability_score: 74,
                   target_date: Date.current + 1,
                   summary: "Moisture deficit expected.", yield_impact: "-0.04%")
    AiInsight.new(
      insight_type: insight_type,
      probability_score: probability_score,
      target_date: target_date,
      summary: summary,
      prediction_data: { "yield_impact" => yield_impact }
    )
  end


  def render_component(visions:)
    ApplicationController.renderer.render(component_class.new(visions: visions), layout: false)
  end

  let(:visions) { [ mock_insight, mock_insight(insight_type: "biodiversity_trend", probability_score: 88) ] }
  let(:html) { render_component(visions: visions) }

  describe "header section" do
    it "renders the Strategic Forecast Matrix heading" do
      expect(html).to include("Strategic Forecast Matrix")
    end

    # [ARCH.84] ⚖️ Обидва приклади цементували вигадане число, і другий зізнавався в
    # назві — «shows the STATIC AI confidence value». Заголовну впевненість знято:
    # це був агрегат над картками, а кожна `ForecastCard` уже показує власну
    # `probability_score` чесно. Пін негативний і НАЗВАНИЙ, а не мовчазно видалений —
    # інакше повернення літерала пройшло б зеленим.
    it "never prints a headline confidence — the number had no source" do
      expect(html).not_to include("94.2%")
      expect(html).not_to include("AI Confidence")
    end
  end

  # ⊕ [DOC-T.131 · W1] Прогноз емісії SCC («очікуваний врожай» з покриттям) знято разом із мінтом.
  it "renders no emission forecast (W1)" do
    expect(html).not_to include("Projected 24h Emission")
  end

  # Без другої половини пін проходив би й на компоненті, що малює порожній стан
  # ЗАВЖДИ — тобто поверх карток.
  describe "empty visions list" do
    let(:empty_html) { render_component(visions: []) }

    it "explains that no producer exists, rather than staying blank" do
      expect(empty_html).to include("No forecasts are produced yet.")
      expect(empty_html).to include("daily health summaries only")
    end

    it "keeps the header" do
      expect(empty_html).to include("Strategic Forecast Matrix")
    end

    it "does NOT show the explanation once forecasts exist" do
      expect(html).not_to include("No forecasts are produced yet.")
    end
  end
end
