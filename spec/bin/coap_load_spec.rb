# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# Виконується сам скрипт; чому текстом, а не `load`, — шапка `spec/bin/forest_simulator_spec.rb`.
RSpec.describe "bin/coap_load" do # rubocop:disable RSpec/DescribeClass
  let(:script) { Rails.root.join("bin/coap_load") }

  def run_cli(*argv)
    stub_const("ARGV", argv)
    Module.new { def self.warn(*) = nil }.module_eval(script.read, script.to_s, 1)
  rescue SystemExit
    nil
  end

  before do
    allow(SilkenNet::LoadTest::Provisioning).to receive_messages(provision: :forest, teardown: nil)
    allow(SilkenNet::LoadTest::DrainBench).to receive_messages(run_backlog: {}, run_arrival: {})
  end

  %w[--drain --arrival].each do |mode|
    it "#{mode} на слоті production відмовляється, не завівши жодного дерева" do
      ENV["DEPLOYMENT_SLOT"] = "production"

      expect { expect { run_cli(mode, "--lambda", "5") }.to output(/слоті `production`/).to_stderr }.to output.to_stdout
      expect(SilkenNet::LoadTest::Provisioning).not_to have_received(:provision)
    end
  end

  it "друкує звіт до прибирання: збій прибирання не забирає виміряного" do
    allow(SilkenNet::LoadTest::DrainBench).to receive(:run_backlog).and_return({ throughput_jobs_s: 12.3 })
    allow(SilkenNet::LoadTest::Provisioning).to receive(:teardown).and_raise(ActiveRecord::InvalidForeignKey)

    expect { expect { run_cli("--drain") }.to raise_error(ActiveRecord::InvalidForeignKey) }
      .to output(/"throughput_jobs_s": 12.3/).to_stdout
  end
end
