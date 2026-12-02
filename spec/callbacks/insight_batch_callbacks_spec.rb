# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe InsightBatchCallbacks do
  describe "#on_success" do
    it "enqueues ClusterHealthCheckWorker with the date" do
      status = Sidekiq::Batch::Status.new("test-bid")
      options = { "date" => "2026-03-06" }

      described_class.new.on_success(status, options)

      expect(ClusterHealthCheckWorker.jobs.size).to eq(1)
      expect(ClusterHealthCheckWorker.jobs.first["args"]).to eq([ "2026-03-06" ])
    end

    it "logs batch completion with date" do
      status = Sidekiq::Batch::Status.new("abc123")
      options = { "date" => "2026-03-06" }

      allow(Rails.logger).to receive(:info).with(/Батч abc123 завершено.*2026-03-06/)

      described_class.new.on_success(status, options)

      expect(Rails.logger).to have_received(:info).with(/Батч abc123 завершено.*2026-03-06/)
    end
  end
end
