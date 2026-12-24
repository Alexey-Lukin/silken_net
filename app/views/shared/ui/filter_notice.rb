# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Views
  module Shared
    module UI
      # Каже, що список відфільтровано, і дає вихід на повний. Без цього рядка відфільтрована
      # видача невідрізнима від повної, а порожній результат читається як «записів немає».
      # Пара до `Pagination(filters:)`: та проводить фільтр у посилання, ця робить його видимим.
      class FilterNotice < ApplicationComponent
        # @param filters [Hash] активні фільтри списку (порожньо — рядка немає)
        # @param clear_href [String] адреса списку без фільтрів
        # @param clear_label [String, nil] що саме там буде, коли це не «всі»: `/alerts` без
        #   фільтрів — лише активні, і «Показати всі» обіцяло б закриті
        def initialize(filters:, clear_href:, clear_label: nil)
          @filters = filters
          @clear_href = clear_href
          @clear_label = clear_label
        end

        def view_template
          return if @filters.empty?

          div(class: "flex items-center gap-3 border border-gaia-border bg-gaia-surface-sunken px-4 py-2") do
            span(class: "text-mini uppercase tracking-widest text-gaia-text-muted") { t("ui.filter_notice.filtered") }
            a(
              href: @clear_href,
              class: "text-mini uppercase tracking-widest text-gaia-primary-strong hover:text-gaia-text-strong " \
                     "focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-gaia-primary-strong"
            ) { @clear_label || t("ui.filter_notice.clear") }
          end
        end
      end
    end
  end
end
