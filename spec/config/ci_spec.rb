# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "spec_helper"
require_relative "../support/repo_root"

# Виконується сам `config/ci.rb`; кроки тут не запускаються, а записуються.
RSpec.describe "config/ci.rb" do # rubocop:disable RSpec/DescribeClass
  let(:commands) do
    steps = []
    recorder = Object.new
    recorder.define_singleton_method(:step) { |_title, command| steps << command }
    stub_const("CI", Module.new { define_singleton_method(:run) { |&block| recorder.instance_eval(&block) } })
    load REPO_ROOT.join("config/ci.rb")
    steps.flat_map { |command| command.split(" && ") }
  end

  # Сід лишає тестову базу повною, а сюїта на непорожній не стартує — ні ця, ні завтрашній `bin/rspec`.
  it "готує базу наново одразу після сіда" do
    after_seed = commands.drop(commands.rindex { |command| command.include?("db:seed") } + 1)

    expect(after_seed).to start_with(a_string_including("db:test:prepare"))
  end
end
