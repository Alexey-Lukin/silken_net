# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"
require "rake"
require "tempfile"

# Вирок команди — її код виходу: за ним судять подію 5 → 6 сервера (`00_03 §4.1`). Саму звірку судить
# spec/lib/silken_net/load_test/frame_ledger_spec.rb.
RSpec.describe "bench:ledger" do # rubocop:disable RSpec/DescribeClass
  let(:file) { Tempfile.new("forest_ledger") }
  let(:tree) { create(:tree) }
  let(:frame) do
    SilkenNet::LoadTest::FrameLedger::Frame.new(queen_uid: "SNET-Q-00000001", did: tree.did, rssi: -61, voltage_mv: 3300,
                                                temperature_c: -4, metabolism_s: 1800, mesh_ttl: 3, bio_status: 0)
  end

  before { SilkenNet::LoadTest::FrameLedger.new(file.path).append([ frame ], sent_at: 1.hour.ago, acknowledged: true) }
  after  { file.close! }

  def run_task
    previous = Rake.application
    Rake.application = Rake::Application.new
    Rake::Task.define_task(:environment)
    load Rails.root.join("lib/tasks/bench.rake").to_s
    Rake::Task["bench:ledger"].invoke(file.path)
  ensure
    Rake.application = previous
  end

  it "кадр у базі — друкує звіт і виходить із нулем" do
    create(:telemetry_log, tree: tree, created_at: 59.minutes.ago, **frame.to_h.except(:did))

    expect { run_task }.to output(/✅ кожен із 1/).to_stdout
  end

  it "кадру в базі немає — друкує звіт і виходить з одиницею" do
    expect { run_task }.to raise_error(SystemExit) { |exit| expect(exit.status).to eq(1) }
      .and output(/⛔ із 1 підтверджених кадрів немає в базі 1/).to_stdout
  end
end
