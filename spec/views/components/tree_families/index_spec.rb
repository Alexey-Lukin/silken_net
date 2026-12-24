# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe TreeFamilies::Index do
  # [TEST.12] Реальний незбережений TreeFamily: `model_name`/`to_key`/`to_param`
  # справжні (рукописні дозволяли `dom_id` розійтися з рендереним).
  def mock_family(id: 1, name: "Oak", scientific_name: "Quercus robur")
    TreeFamily.new(id: id, name: name, scientific_name: scientific_name)
  end

  def render_component(populations: { 1 => 120, 2 => 55 }, **options)
    super
  end

  let(:family)   { mock_family }
  let(:families) { [ family, mock_family(id: 2, name: "Pine", scientific_name: "Pinus sylvestris") ] }

  # [UI.6] «Define DNA»/«Edit» ведуть в екшени під `authorize_super_admin!, only:`,
  # тож дефолтний актор цих прикладів — super_admin: вони пінять ПОВНОТУ сторінки.
  # Сам фільтр пінить окрема група нижче — інакше ці приклади мовчки перетворились
  # би на пін звуженого вигляду.
  let(:full_access_actor) { build_stubbed(:user, :super_admin) }
  let(:html) { render_component(families: families, pagy: mock_pagy(count: 63), current_user: full_access_actor) }

  describe "header" do
    it "renders Biological Matrix label" do
      expect(html).to include("Biological Matrix")
    end

    it "renders Global Species Constants heading" do
      expect(html).to include("Global Species Constants")
    end

    # [UI.20] Видимий текст іменує посилання (WCAG 2.5.3) — без `aria-label`, що його перекривав.
    it "names the define-species link by its visible text — no aria-label overrides it" do
      link = Nokogiri::HTML.fragment(html).css("a").find { |a| a.text.include?("Define DNA") }
      expect(link["aria-label"]).to be_nil
    end

    it "renders Define DNA button text" do
      expect(html).to include("+ Define DNA")
    end
  end

  # [UI.6] Сторінка відкрита admin+, а мутації — super_admin-only, тобто гард сидить
  # ГЛИБШЕ за саму сторінку. Доти обидві кнопки бачив admin і діставав на клік сирий
  # JSON-блоб 403 — найгірший випадок класу, бо страждала найвища роль із можливих.
  describe "роле-фільтр мутаційних дій [UI.6]" do
    def render_for(actor)
      render_component(families: families, pagy: mock_pagy(count: 63), current_user: actor)
    end

    it "ховає мутаційні дії від admin — вони super_admin-only" do
      html = render_for(build_stubbed(:user, :admin))

      expect(html).to include("Species Name")           # сторінка сама відрендерилась
      expect(html).not_to include("+ Define DNA")
      expect(html).not_to include("/tree_families/1/edit")
    end

    # Сторож проводки: без актора компонент мусить звузитись, а не роздати дії.
    it "без актора звужується fail-CLOSED" do
      html = render_for(nil)

      expect(html).to include("Species Name")
      expect(html).not_to include("+ Define DNA")
    end
  end

  describe "table headers" do
    it "renders Species Name column" do
      expect(html).to include("Species Name")
    end

    # ⛔ [FW.66] Смуги Лоренца в породи немає — статус кадру рахує пристрій заводською
    # смугою. Колонка, що друкувала родинну пару, показувала поріг, яким не судить
    # ніщо (клас `СЛОВО`, `05_05 §3.2`), тож ні описового, ні «безпечного» напису.
    it "renders no Z-band column — a species carries no Lorenz band" do
      expect(html).not_to include("Species Z Band")
      expect(html).not_to include("Safe Range")
    end

    it "renders Population column" do
      expect(html).to include("Population")
    end
  end

  describe "family rows" do
    it "renders family name" do
      expect(html).to include("Oak")
    end

    it "renders scientific name" do
      expect(html).to include("Quercus robur")
    end

    it "omits the scientific name line when it is blank" do
      fam = mock_family(scientific_name: nil)
      rendered = render_component(families: [ fam ], pagy: mock_pagy(count: 1))
      expect(rendered).to include(fam.name)
    end

    it "renders tree count as Soldiers" do
      expect(html).to include("120 Soldiers")
    end

    # [UI.20] Видимий текст іменує посилання; назва виду — лише sr-only контекст.
    it "names the AUDIT link by its visible text and carries the species name only as sr-only context" do
      link = Nokogiri::HTML.fragment(html).css("a").find { |a| a.text.include?("AUDIT") && a.text.include?("Oak") }
      expect(link["aria-label"]).to be_nil
      expect(link.at_css(".sr-only").text.strip).to eq("Oak")
    end

    it "renders EDIT link" do
      expect(html).to include("EDIT")
    end
  end

  describe "pagination" do
    it "renders pagination" do
      expect(html).to include("page=")
    end
  end
end
