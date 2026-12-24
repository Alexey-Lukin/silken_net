# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Dashboard
  class Map < ApplicationComponent
    # 🔴 [UI.4] `map_total` — підстава під числом HUD'а, і вона БЕЗ дефолту:
    # `nil` мовчав би так само, як «стеля не досягнута», тобто забута проводка
    # читалась би як здоровий екран (прецеденти — PERF.1 `latest_logs`,
    # ARCH.84 `health_measured`).
    def initialize(trees:, organization:, map_total:)
      @trees = trees
      @organization = organization
      @map_total = map_total
    end

    def view_template
      # Підключаємо CSS Leaflet прямо тут для капсуляції.
      # ⚠️ [TEST.7] Локальна копія (`vendor/assets/stylesheets/leaflet/`), НЕ CDN:
      # доки JS і CSS їхали з чужих доменів, мапа падала рівно тоді, коли той
      # домен був недосяжний — і саме це робило браузерний сценарій на неї
      # невідтворюваним (два прогони того самого коду давали 7 і 0 pane'ів).
      link(rel: "stylesheet", href: asset_path("leaflet/leaflet.css"))

      # Контролер — на спільному предку: полотно (Leaflet) і вузли даних (сервер) стоять поруч, а не одне в одному.
      # [ARCH.84] Підпис стану «не виміряно» їде ОДНИМ value на контейнер, а не атрибутом на кожному вузлі: попап його
      # читає, коли `data-stress` відсутній.
      # [UI.19] CARTO-ключ — публічний за природою (їде в URL тайла); у деплої він в env.secret, лише щоб не осісти в
      # git. `nil` Phlex не рендерить → без ключа лишається keyless URL.
      div(class: "w-full h-[500px] border border-gaia-border bg-gaia-surface relative z-0 overflow-hidden",
          data: { controller: "map", action: "turbo:morph@document->map#redraw",
                  map_unmeasured_label_value: t(".unmeasured"),
                  map_deceased_label_value: t(".deceased"),
                  map_threats_value: threats.to_json,
                  map_api_key_value: ENV["CARTO_API_KEY"].presence }) do
        # Підписка скоуплена організацією глядача: ім'я стріму детерміноване,
        # тож голий рядок посадив би весь застосунок в ОДИН канал і роздав
        # координати чужого флоту. Без організації підписки нема (fail-closed).
        turbo_stream_from TurboStreams::Name.org(:map, @organization) if @organization

        # ⛔ Без `data-turbo-permanent`: він діє на будь-якому Turbo-рендері, а від морфу полотно боронить себе саме.
        div(id: "geospatial_map_canvas",
            data: { map_target: "canvas", action: "turbo:before-morph-element->map#keepCanvas" },
            class: "w-full h-full z-0")

        div(id: "map_data_nodes", class: "hidden") do
          @trees.each { |tree| render Dashboard::MapNode.new(tree: tree) }
        end

        # Неоновий HUD
        div(class: "absolute top-4 left-4 z-[400] bg-gaia-surface/80 border border-gaia-border p-3 backdrop-blur-md pointer-events-none") do
          h3(class: "text-tiny uppercase tracking-widest text-gaia-primary-strong mb-1 flex items-center gap-2") do
            div(class: "w-2 h-2 rounded-full bg-gaia-primary-strong animate-pulse")
            plain t(".heading")
          end
          # `.size`, а не `.count`: колекція вже завантажена рендером вузлів
          # вище, тож `.count` слав би ДРУГИЙ SQL (обгорнутий COUNT) на кожен
          # показ дашборду. ⚠️ Підпис каже «на мапі», а не «живих активних»: набір — усі
          # геолоковані дерева, і мапа навмисно показує й загиблі, й зняті.
          p(class: "text-mini text-gaia-text-subtle font-mono") { t(".nodes_on_map", count: @trees.size) }
          # 🔴 [UI.4] Стеля `MAP_NODE_LIMIT` доти була видима ЛИШЕ тому, хто читав
          # контролер: екран друкував зрізане число як факт про флот, тобто підмножина
          # подавалась виміром цілого. `measurement_coverage` мовчить на повному
          # покритті, тож рядок зʼявляється рівно тоді, коли він щось означає — і
          # ключ спільний із рештою дерева (`ui.measurement.coverage`), нових міток нуль.
          coverage = measurement_coverage(@trees.size, @map_total)
          p(class: "text-micro text-status-warning-text font-mono mt-1") { coverage } if coverage
        end
      end
    end

    private

    # Рід тривоги → [знак, слово], обидва зі спільних домів. Вузол несе сам лише рід: слово в нього поклав би продюсер
    # броадкасту, а він мови глядача не знає.
    def threats
      EwsAlert.alert_types.keys.index_with do |type|
        [ TreeChronicle::TextFormatter.alert_icon(type), TreeChronicle::TextFormatter.alert_type_title(type) ]
      end
    end
  end
end
