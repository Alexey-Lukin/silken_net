# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Clusters::Status do
  # Стан читають і око, і диктор: колір мусить збігатись зі словом, інакше зелений поруч із «сигналу немає» переважить.
  {
    { threats: true, heard: true } => [ "Threat Detected", "bg-status-danger-accent" ],
    { threats: true, heard: false } => [ "Threat Detected", "bg-status-danger-accent" ],
    { threats: false, heard: true } => [ "No critical threats", "bg-gaia-primary-strong" ],
    { threats: false, heard: false } => [ "No signal", "bg-status-neutral-accent" ]
  }.each do |state, (verdict, lamp)|
    it "says «#{verdict}» in its own colour when #{state}" do
      page = Nokogiri::HTML5.fragment(render_component(**state))

      expect(page.text).to eq(verdict)
      expect(page.at_css("[aria-hidden]")["class"].split).to include(lamp)
    end
  end

  it "refuses to render without knowing whether the sector is heard" do
    expect { described_class.new(threats: false) }.to raise_error(ArgumentError, /heard/)
  end
end
