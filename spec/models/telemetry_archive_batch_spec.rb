# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [E.60 Фаза 1б] Реєстр mint-anchored архів-батчів: валідації кореня й NULL-root
# build_failed поза unique (пін-ногу з її CAS-терміналами знято зрізом W5).
RSpec.describe TelemetryArchiveBatch, type: :model do
  let(:root) { "a" * 64 }

  describe "validations" do
    it "accepts a 64-hex archive_root" do
      expect(described_class.new(archive_root: root, token_type: :carbon_coin)).to be_valid
    end

    it "rejects a non-hex archive_root" do
      batch = described_class.new(archive_root: "Z" * 64, token_type: :carbon_coin)
      expect(batch).not_to be_valid
    end

    it "requires archive_root unless build_failed" do
      expect(described_class.new(token_type: :carbon_coin)).not_to be_valid
      expect(described_class.new(token_type: :carbon_coin, status: :build_failed)).to be_valid
    end
  end

  describe "unique index (archive_root, token_type) WHERE archive_root IS NOT NULL" do
    it "deduplicates via create_or_find_by for the same root+token" do
      first = described_class.create!(archive_root: root, token_type: :carbon_coin)
      dup = described_class.create_or_find_by(archive_root: root, token_type: :carbon_coin)
      expect(dup.id).to eq(first.id)
    end

    it "keeps the same root for different token types as SEPARATE rows" do
      described_class.create!(archive_root: root, token_type: :carbon_coin)
      expect {
        described_class.create!(archive_root: root, token_type: :forest_coin)
      }.to change(described_class, :count).by(1)
    end

    it "does not collide multiple NULL-root build_failed rows (у т.ч. крос-токен)" do
      2.times { described_class.create!(token_type: :carbon_coin, status: :build_failed) }
      described_class.create!(token_type: :forest_coin, status: :build_failed)
      expect(described_class.status_build_failed.count).to eq(3)
    end
  end
end
