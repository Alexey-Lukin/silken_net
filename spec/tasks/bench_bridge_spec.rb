# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"
require "rake"

# Команда, яку людина вставляє з RUNBOOK §6, «День першого кадру», (8). Сам міст судить spec/lib/frame_bridge_spec.rb.
RSpec.describe "bench:bridge" do # rubocop:disable RSpec/DescribeClass
  def run_task(*args)
    previous = Rake.application
    Rake.application = Rake::Application.new
    Rake::Task.define_task(:environment)
    load Rails.root.join("lib/tasks/bench.rake").to_s
    Rake::Task["bench:bridge"].invoke(*args)
  ensure
    Rake.application = previous
  end

  # Вставили іншого дня, не змінивши дати теки; назвали саму теку; забули аргумент.
  [ "bench_artifacts/учора/rx.txt", "spec/tasks", nil ].each do |journal|
    it "журнал #{journal.inspect} — рядок із ⛔, а не трасування" do
      expect { run_task(*journal) }.to raise_error(SystemExit).and output("⛔ Немає файла «#{journal}».\n").to_stderr
    end
  end
end
