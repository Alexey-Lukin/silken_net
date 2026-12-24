# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Maintenance
  # Одна сторінка галереї у власному фреймі: сітка кадрів і під нею фрейм наступної сторінки
  # з посиланням «ще». Перша приходить у `PhotoGallery`, решту віддає екшен `photos`.
  class PhotosPage < ApplicationComponent
    def initialize(record:, photos:, pagy:, editable: false)
      @record   = record
      @photos   = photos
      @pagy     = pagy
      @editable = editable
    end

    # `target` — уся галерея: видалення кадру з будь-якої сторінки мусить оновити й лічильник.
    def view_template
      turbo_frame_tag(frame_id(@pagy.page), target: gallery_frame_id, class: "block") do
        render_grid
        render_next_page
      end
    end

    private

    def frame_id(page) = PhotoGallery.page_frame_dom_id(@record.id, page)

    def next_frame_id = frame_id(@pagy.next)

    def gallery_frame_id = PhotoGallery.frame_dom_id(@record.id)

    def render_grid
      div(
        class: "grid grid-cols-2 sm:grid-cols-3 gap-3",
        id: PhotoGallery.grid_dom_id(@pagy.page)
      ) do
        @photos.each do |photo|
          render Views::Shared::UI::PhotoCard.new(photo: photo, record: @record, editable: @editable)
        end
      end
    end

    def render_next_page
      return unless @pagy.next

      turbo_frame_tag(next_frame_id, target: gallery_frame_id, class: "block mt-3") do
        div(class: "text-center") do
          a(
            href: photos_maintenance_record_path(@record, page: @pagy.next),
            data: { turbo_frame: next_frame_id },
            class: "inline-block px-6 py-2 border border-gaia-border text-gaia-text-muted " \
                   "hover:border-gaia-primary hover:text-gaia-primary-strong uppercase text-mini " \
                   "focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-gaia-primary-strong " \
                   "tracking-widest transition-all font-mono"
          ) do
            t(".load_more", remaining: @pagy.count - (@pagy.page * PhotoGallery::PHOTOS_PER_PAGE))
          end
        end
      end
    end
  end
end
