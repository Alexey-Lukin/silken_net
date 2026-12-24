# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::PhotosPage do
  # [TEST.12] Реальний `Pagy::Offset` — той самий клас, що будує прод; доти фікстура
  # переписувала формулу сторінок власноруч і задавала `next` НЕЗАЛЕЖНО від `count`.
  def build_pagy(count: 6, page: 2)
    Pagy::Offset.new(count: count, page: page, limit: Maintenance::PhotoGallery::PHOTOS_PER_PAGE)
  end

  def build_record(id: 11) = MaintenanceRecord.new(id: id)

  def build_photo(name: "evidence.jpg")
    photo = OpenStruct.new(
      filename: ActiveStorage::Filename.new(name),
      byte_size: 1_024_000,
      representable?: true
    )
    photo.define_singleton_method(:variant) { |_style| "variant_thumb" }
    photo
  end

  def render_component(record:, photos:, pagy:, editable: false)
    ApplicationController.renderer.render(
      component_class.new(record: record, photos: photos, pagy: pagy, editable: editable),
      layout: false
    )
  end

  let(:record) { build_record }
  let(:pagy) { build_pagy }
  let(:html) { render_component(record: record, photos: [], pagy: pagy) }

  # Turbo кладе відповідь у фрейм із ТИМ САМИМ id, замінюючи вміст цілком. Доки id був один на
  # всі сторінки, друга заміняла перші шість кадрів, і порівняти «до» з «після» було нічим.
  describe "turbo frame" do
    let(:doc) { Nokogiri::HTML5.fragment(render_component(record: record, photos: [ build_photo ], pagy: build_pagy(count: 18, page: 2))) }

    it "answers into its OWN page's frame, never into the gallery's" do
      expect(doc.at_css("turbo-frame")["id"]).to eq("maintenance_photos_11_page_2")
      expect(doc.css("turbo-frame#maintenance_photos_11")).to be_empty
    end

    it "leaves a frame for the next page below the grid, and the link aims at it" do
      following = doc.at_css("#maintenance_photos_11_page_2 > #photos_grid_page_2 + turbo-frame")

      expect(following["id"]).to eq("maintenance_photos_11_page_3")
      expect(following.at_css("a")["data-turbo-frame"]).to eq("maintenance_photos_11_page_3")
      expect(following.at_css("a")["href"]).to eq("/maintenance_records/11/photos?page=3")
    end

    # Видалення кадру з другої сторінки мусить оновити й лічильник, що стоїть над усіма.
    it "sends everything else back to the whole gallery" do
      expect(doc.css("turbo-frame").map { |frame| frame["target"] }.uniq).to eq([ "maintenance_photos_11" ])
    end
  end

  describe "photo grid" do
    it "renders the page-specific grid ID for page 2" do
      expect(html).to include('id="photos_grid_page_2"')
    end

    it "renders an empty grid when no photos" do
      expect(html).to include("photos_grid_page_2")
    end
  end

  describe "load more link" do
    it "renders load more when pagy.next is present" do
      pagy_with_next = build_pagy(count: 18, page: 2)
      html = render_component(record: record, photos: [], pagy: pagy_with_next)
      expect(html).to include("Load More")
    end

    it "does not render load more when on last page" do
      html = render_component(record: record, photos: [], pagy: build_pagy(count: 6, page: 2))
      expect(html).not_to include("Load More")
    end

    it "includes correct next page in load more link" do
      pagy_with_next = build_pagy(count: 18, page: 2)
      html = render_component(record: record, photos: [], pagy: pagy_with_next)
      expect(html).to include("page=3")
    end
  end

  describe "editable mode" do
    # 🔴 Доти цей блок ніколи не ставив `editable: true` — тобто єдине, що цей прапорець
    # вмикає (кнопка видалення фото), не перевірялось у жодному прикладі, а назва обіцяла
    # «editable mode». Дефолт fail-closed, тож пара потрібна ОБИДВА боки: негативний
    # доводить, що кнопки нема без права, позитивний — що проводка `editable:` жива.
    it "renders the delete button only when editable" do
      photos = [ build_photo ]
      editable = render_component(record: record, photos: photos, pagy: build_pagy, editable: true)
      readonly = render_component(record: record, photos: photos, pagy: build_pagy, editable: false)

      # Саме `action=`: той самий шлях, але посиланням, несе й показ фото.
      delete_action = %(action="#{maintenance_record_photo_path(record, photos.first)}")
      expect(editable).to include(delete_action)
      expect(readonly).not_to include(delete_action)
    end

    it "renders without errors in non-editable mode" do
      expect(html).to include("photos_grid_page_2")
    end
  end

  describe "photo card rendering" do
    it "renders PhotoCard for each photo" do
      html = render_component(record: record, photos: [ build_photo ], pagy: build_pagy)
      expect(html).to include("evidence.jpg")
    end
  end
end
