# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "open3"
require "rbconfig"
require "tmpdir"

# Регенератор женеться з `--write` у тимчасовому дереві: шлях доку він виводить від себе самого.
# Сторінка там своя, а не копія живої: `docs/**/*.md` не входить у фільтр джоби, де біжить ця спека,
# тож правка живої 06_03 червонила б її аж у чужому діфі.
RSpec.describe "scripts/metric_registry_table.rb" do # rubocop:disable RSpec/DescribeClass
  let(:dir) { Dir.mktmpdir("metric-table") }
  let(:script) { File.join(dir, "scripts/metric_registry_table.rb") }
  let(:page) { File.join(dir, "docs/06_03_Prometheus_Observability.md") }

  before do
    %w[scripts/metric_registry_table.rb config/initializers/prometheus.rb].each do |rel|
      FileUtils.mkdir_p(File.join(dir, File.dirname(rel)))
      FileUtils.cp(File.expand_path("../../#{rel}", __dir__), File.join(dir, rel))
    end
    FileUtils.mkdir_p(File.dirname(page))
    File.write(page, %w[Counters Gauges Histograms].map do |label|
      "**#{label}:**\n\n| Metric | Ярус | Labels | Призначення |\n|---|---|---|---|\n| — | — | — | — |\n\nПроза.\n\n"
    end.join)
    regenerate # перший прогін засіває рядки всіх метрик реєстру
  end

  after { FileUtils.remove_entry(dir) }

  # Код виходу; сторінку править сам скрипт.
  def regenerate
    Open3.capture2e(RbConfig.ruby, script, "--write", chdir: dir).last.exitstatus
  end

  def metric_rows = File.readlines(page).grep(/\A\| `silkennet_/)

  def with_prose(row, prose) = "#{row[/\A(?:\|[^|]*){3}\|/]} #{prose} |\n"

  {
    "екранована риска" => 'Стани `sent\|confirmed` — обидва рахуються.',
    "подвоєний бекслеш" => 'Шлях `C:\\\\logs` — дослівно.',
    "посилання на групу" => 'Заміна `\0` — дослівно.'
  }.each do |axis, prose|
    it "не міняє прози рядка: #{axis}" do
      row = metric_rows.first
      edited = File.read(page).sub(row) { with_prose(row, prose) }
      File.write(page, edited)

      expect(regenerate).to eq(0)
      expect(File.read(page)).to eq(edited).and include(prose)
    end
  end

  it "засіває рядок нової метрики, а рукописної прози сусіднього не чіпає" do
    seeded = File.read(page)
    fresh, neighbour = metric_rows.first(2)
    expected = seeded.sub(neighbour) { with_prose(neighbour, "Рукописна проза.") }
    File.write(page, expected.sub(fresh, ""))

    expect(regenerate).to eq(0)
    expect(File.read(page)).to eq(expected)
  end
end
