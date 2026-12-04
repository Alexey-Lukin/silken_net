# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module OracleVisions
  class Index < ApplicationComponent
    # ⊕ [DOC-T.131 · W1] Прогноз емісії SCC («очікуваний врожай» з покриттям, ARCH.84) знято
    # разом із мінтом.
    #
    # ⚖️ [UI.7, присуд founder 2026-08-15] Пульт симуляції знято ЦІЛКОМ разом із
    # дією `#simulate`: фічі не існувало на ЖОДНОМУ ярусі — форма цілилась у `div`
    # замість `<turbo-frame>` (Turbo мовчки ігнорує), контролер кликав
    # `SimulationWorker`, якого в дереві немає, а імена повзунків
    # (`variables[temp_offset]`…) не перетинались із permit-списком контролера
    # (`:sigma/:rho/:beta`) — тобто навіть із живим воркером не доїхало б жодне
    # значення. Разом пішла й стрічка `#simulation_results`: вічно порожня коробка
    # з пульсуючою крапкою й підписом «активні симуляції» при нулі продюсерів.
    # Той самий присуд, що в [UI.14]: коли виконавця немає, чесніше не обіцяти.
    def initialize(visions:)
      @visions = visions
    end

    def view_template
      div(class: "space-y-6") do
        header_section

        if @visions.any?
          @visions.each { |vision| render OracleVisions::ForecastCard.new(insight: vision) }
        else
          render_empty_state
        end
      end
    end

    private

    # 🔴 [ARCH.103] Порожнеча тут СТРУКТУРНА, і доти вона не мала голосу взагалі:
    # `@visions.each` по порожньому відношенні не рендерить нічого, тож у проді
    # сторінка показувала самотню шапку й пустоту під нею — читається як «зараз
    # прогнозів немає», тобто як тимчасовий стан.
    #
    # Насправді стан постійний, і роблять його ДВА незалежні механізми:
    #   · писач штампує `AiInsight.reporting_date` = **вчорашню** UTC-добу, а
    #     `scope :upcoming` бере `target_date >= сьогодні` — множини диз'юнктні
    #     за побудовою, тож жоден згенерований рядок сюди не потрапляє НІКОЛИ;
    #   · `InsightGeneratorService` створює лише `daily_health_summary`; три
    #     прогнозні члени enum'а (`drought_probability` · `carbon_yield_forecast` ·
    #     `biodiversity_trend`) не пише ніхто, крім `db/seeds.rb`.
    # Тобто все, що ця сторінка колись показувала, приходило з сідів.
    #
    # ⚖️ Текст свідомо називає ВІДСУТНІСТЬ ВИРОБНИКА, а не «поки порожньо»: доки
    # продуктове питання (чи прогноз-інсайт узагалі наш продукт) відкрите, чесне
    # «виробника немає» щоразу піднімає його власнику, а «зачекайте» — ховає.
    def render_empty_state
      render Views::Shared::UI::EmptyState.new(
        title: t(".empty_title"),
        icon: "◇",
        description: t(".empty_description")
      )
    end

    def header_section
      div(class: "p-6 border border-gaia-border bg-gaia-surface/80 backdrop-blur-md") do
        div do
          h3(class: "text-tiny uppercase tracking-[0.5em] text-gaia-text-muted") { t(".title") }
          # [ARCH.84] ⚖️ Заголовну «впевненість ШІ» знято 2026-08-16: значення було
          # ЛІТЕРАЛОМ в аргументі `t(...)` — перший сайт класу, де вигадане число стоїть
          # не в колонці, тож обидва доменні зонди (колонка без писача · одиниця без
          # тракту) були до нього сліпі. Не переведено в «не виміряно», бо це АГРЕГАТ
          # над картками нижче: кожна `ForecastCard` уже показує власну
          # `probability_score` чесно, а прогноз-інсайтів `InsightGeneratorService` не
          # створює взагалі (лише `daily_health_summary`). Четвертий поверх над трьома
          # чесними — той самий клас, що `ARCH.101` зрізав на дашборді.
        end
      end
    end
  end
end
