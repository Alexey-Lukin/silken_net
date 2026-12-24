# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Views::Shared::UI::RelativeTime do
  describe "with a datetime" do
    let(:datetime) { Time.zone.parse("2026-03-14 04:00:00 UTC") }
    let(:html) { render_component(datetime: datetime) }

    it "renders a <time> tag" do
      expect(html).to include("<time")
      expect(html).to include("</time>")
    end

    it "includes the ISO 8601 datetime attribute" do
      expect(html).to include("datetime=\"#{datetime.iso8601}\"")
    end

    it "includes the full timestamp in the title attribute" do
      expect(html).to include("title=\"14.03.26 // 04:00:00 UTC\"")
    end

    it "displays relative time with 'ago' suffix" do
      expect(html).to include('ago')
    end

    it "uses design system text-muted token" do
      expect(html).to include("text-gaia-text-muted")
    end

    # Регресія, яку ця спека не бачила: суфікс `" ago"` був сирим Ruby-літералом,
    # приклеєним до ЛОКАЛІЗОВАНОГО `time_ago_in_words`. Поки `rails-i18n` не
    # вантажився, обидві половини були англійські й дефект виглядав послідовним;
    # щойно проміжок став перекладатись — вийшло «3 хвилини ago». Тож перевіряти
    # треба не наявність «ago», а ВІДСУТНІСТЬ англійського хвоста в чужій локалі.
    it "carries no English suffix in a non-English locale" do
      uk_html = I18n.with_locale(:uk) { render_component(datetime: datetime) }

      expect(uk_html).not_to include("ago")
      expect(uk_html).to include("тому")
    end

    # Прийменникові мови ставлять маркер ПЕРЕД проміжком — конкатенацією це не
    # виражається, тому ключ шаблонний. Пін ловить регрес у бік «суфікса».
    it "renders the marker before the interval in a preposition-first locale" do
      lv_html = I18n.with_locale(:lv) { render_component(datetime: datetime) }

      expect(lv_html).to match(/>\s*pirms .+</)
    end
  end

  describe "with a nil datetime" do
    let(:html) { render_component(datetime: nil) }

    it "renders a dash" do
      expect(html).to include("—")
    end

    it "does not render a time tag" do
      expect(html).not_to include("<time")
    end
  end

  describe "with custom CSS class" do
    let(:datetime) { 5.minutes.ago }
    let(:html) { render_component(datetime: datetime, css_class: "text-red-500") }

    it "applies the custom class" do
      expect(html).to include("text-red-500")
    end
  end

  describe "with a prefix" do
    let(:datetime) { 5.minutes.ago }
    let(:html) { render_component(datetime: datetime, prefix: "Active ") }

    it "prepends the prefix text" do
      expect(html).to include("Active ")
      expect(html).to match(/Active .+ ago/)
    end
  end
end
