# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"
require "open3"

# Бандл — доказовий файл: `rails 'mrv:lineage_bundle[…]' > bundle.json`, і верифікатор відкидає його цілком через один
# чужий рядок. На сервері логер пише в stdout уже на старті (production.rb), тож судити можна лише справжній процес.
RSpec.describe "mrv:lineage_bundle" do # rubocop:disable RSpec/DescribeClass
  let(:child) do
    <<~RUBY
      require "rake"
      require "json"
      require "time"
      require "logger"

      before_task = Logger.new(STDOUT)
      task(:environment) do
        before_task.warn("логер, народжений до задачі")
        Logger.new(STDOUT).warn("лог старту")
        puts "балакуча бібліотека"
        system("echo дочірня команда")
        Organization = Struct.new(:id) { def self.find(id) = new(id) }
        module Mrv
          LineageReportService = Class.new { def self.call(organization:, from:, to:) = { organization: organization.id, from: from, to: to } }
        end
      end
      load ARGV.fetch(0)
      Rake::Task["mrv:lineage_bundle"].invoke("7", "2026-12-01T00:00:00Z", ARGV.fetch(1))
    RUBY
  end

  def run_task(to: "2026-12-24T00:00:00Z")
    Open3.capture3(RbConfig.ruby, "-e", child, Rails.root.join("lib/tasks/mrv.rake").to_s, to)
  end

  it "лишає stdout самому JSON, а все, що пише старт, іде в stderr" do
    out, err, status = run_task

    expect(status).to be_success, err
    expect(JSON.parse(out)).to include("organization" => "7")
    expect(err).to include("логер, народжений до задачі", "лог старту", "балакуча бібліотека", "дочірня команда")
  end

  # Дані лежать у буфері до самого виходу, а там Ruby помилку запису ковтає: обрізаний бандл мав би код 0.
  it "недописаний файл — помилка задачі" do
    reader, writer = IO.pipe
    reader.close
    pid = Process.spawn(RbConfig.ruby, "-e", child, Rails.root.join("lib/tasks/mrv.rake").to_s, "2026-12-24T00:00:00Z",
                        out: writer, err: File::NULL)
    writer.close

    expect(Process.wait2(pid).last).not_to be_success
  end

  it "без зони в даті — відмова в stderr і порожній файл" do
    out, err, status = run_task(to: "2026-12-24T00:00:00")

    expect(status).not_to be_success
    expect(out).to be_empty
    expect(err).to include("З зоною обовʼязково")
  end
end
