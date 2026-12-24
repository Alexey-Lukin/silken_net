# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Views::Shared::UI::FilterNotice do
  around { |ex| I18n.with_locale(:en) { ex.run } }

  it "announces a filtered list and links back to the full one" do
    html = render_component(filters: { severity: "critical" }, clear_href: "/alerts")

    expect(html).to include("Filtered view")
    expect(Nokogiri::HTML.fragment(html).at_css("a")["href"]).to eq("/alerts")
  end

  it "names what the unfiltered page really holds when it is not «all»" do
    html = render_component(filters: { status: "resolved" }, clear_href: "/alerts", clear_label: "Show all active")

    expect(Nokogiri::HTML.fragment(html).at_css("a").text).to eq("Show all active")
  end

  it "stays silent on the full list" do
    expect(render_component(filters: {}, clear_href: "/alerts")).to be_empty
  end
end
