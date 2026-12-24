# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Maintenance
  # Галерея фотодоказів: шапка зі справжньою кількістю і перша сторінка сітки (`PhotosPage`).
  # Решту сторінок «Завантажити ще» ДОПИСУЄ під попередні: «до» й «після» одного візиту
  # порівнюють поруч, тож перші кадри зникати не сміють.
  class PhotoGallery < ApplicationComponent
    PHOTOS_PER_PAGE = 6

    def initialize(record:, photos:, pagy:, editable: false)
      @record   = record
      @photos   = photos
      @pagy     = pagy
      @editable = editable
    end

    # Шапка — ВСЕРЕДИНІ фрейма: видалення кадру перемальовує його цілком, тож лічильник не
    # відстає від сітки, а форма правки поруч не губить введеного.
    def view_template
      turbo_frame_tag(self.class.frame_dom_id(@record.id)) do
        div(class: "space-y-3") do
          render_header

          if @photos.any?
            render Maintenance::PhotosPage.new(record: @record, photos: @photos, pagy: @pagy, editable: @editable)
          else
            render_empty_state
          end
        end
      end
    end

    # 🔴 [UI.4] Дім target-id галереї: розходження адрес не має симптому — «Завантажити ще»
    # просто перестає щось додавати.
    def self.frame_dom_id(record_id) = "maintenance_photos_#{record_id}"

    # Фрейм ОДНІЄЇ сторінки: спершу тримає посилання «ще», а відповідь кладе на його місце
    # сітку й фрейм наступної. Спільний на всі сторінки id заміняв би перші кадри другими.
    def self.page_frame_dom_id(record_id, page) = "#{frame_dom_id(record_id)}_page_#{page}"

    def self.grid_dom_id(page) = "photos_grid_page_#{page}"

    private

    def render_header
      div(class: "text-mini uppercase tracking-widest text-gaia-text-muted") do
        "#{t('.evidence_heading')} // #{t('.photo_count', count: @pagy.count)}"
      end
    end

    def render_empty_state
      render Views::Shared::UI::EmptyState.new(
        title: t(".empty.title"),
        icon: "📷",
        description: t(".empty.description")
      )
    end
  end
end
