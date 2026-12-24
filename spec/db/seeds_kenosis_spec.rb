# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# Кенозис `db/seeds.rb`: `delete_all` не бачить рядка, записаного кимось іншим, і той рядок валить
# не себе, а корінь. Доти в переліку не було `QattEnvelope` (зовнішній ключ на `gateways`), тож один
# атестований батч робив наступний `db:seed` фатальним на `Gateway.delete_all`; `CcmReplayWindow` і
# `ReplayNonce` ключів не мають, але переживали пересів і відкидали чесні кадри нового лісу.
# ⚠️ Стеля: сам сід тут не біжить — із його тексту беремо лише перелік моделей і його порядок.
RSpec.describe "db/seeds.rb Kenosis list" do # rubocop:disable RSpec/DescribeClass
  let(:wiped) do
    source = Rails.root.join("db/seeds.rb").read
    source[/^\[\n(.*?)^\]\.each do \|model\|/m, 1].to_s.scan(/\b[A-Z]\w+/).map(&:constantize)
  end

  it "covers every model that has a table" do
    Rails.application.eager_load!
    expected = ApplicationRecord.descendants.reject(&:abstract_class?).select { |model| model.base_class == model }

    expect(wiped).to match_array(expected)
  end

  # Порядок судить сама схема, тож нова таблиця з зовнішнім ключем червоніє тут без окремого прикладу.
  it "wipes every child table before the table it points at" do
    order = wiped.map(&:table_name)
    parents_first = order.flat_map do |child|
      parents = ActiveRecord::Base.connection.foreign_keys(child).map(&:to_table).uniq & order
      parents.select { |parent| order.index(parent) < order.index(child) }.map { |parent| "#{parent} before #{child}" }
    end

    expect(parents_first).to be_empty
  end

  it "clears a forest that already holds an attested batch" do
    tree = create(:tree)
    gateway = create(:gateway, cluster: tree.cluster)
    sha = QattEnvelope.record!(envelope: "\x02envelope".b, gateway: gateway, public_key_hex: "ab" * 32, received_at: Time.current)
    create(:telemetry_log, tree: tree, qatt_envelope_sha256: sha)

    expect { wiped.each(&:delete_all) }.not_to raise_error
    expect(wiped.sum(&:count)).to eq(0)
  end
end
