# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "open3"
require "rbconfig"
require "tmpdir"

# Регенератор женеться з `--write` над КОПІЄЮ дерева: шлях доку він виводить від себе самого.
RSpec.describe "scripts/metric_registry_table.rb" do # rubocop:disable RSpec/DescribeClass
  let(:dir) { Dir.mktmpdir("metric-table") }
  let(:script) { "scripts/metric_registry_table.rb" }
  let(:doc) { "docs/06_03_Prometheus_Observability.md" }

  before do
    [ script, doc, "config/initializers/prometheus.rb" ].each do |rel|
      FileUtils.mkdir_p(File.join(dir, File.dirname(rel)))
      FileUtils.cp(File.expand_path("../../#{rel}", __dir__), File.join(dir, rel))
    end
  end

  after { FileUtils.remove_entry(dir) }

  # Перший рядок канонічної таблиці, а не названа метрика: сусідні таблиці сторінки мають інші
  # колонки, а метрику колись знімуть.
  def edit_first_row(text)
    text.sub(/^(\*\*Counters:\*\*\n\n\|.*\n\|.*\n)(\|.*\n)/) do
      head, row = Regexp.last_match.captures
      "#{head}#{yield row}"
    end
  end

  # Править рядок у копії й повертає [текст до прогону, текст після, код виходу].
  def regenerate(&)
    path = File.join(dir, doc)
    before = edit_first_row(File.read(path), &)
    File.write(path, before)
    _out, status = Open3.capture2e(RbConfig.ruby, File.join(dir, script), "--write", chdir: dir)
    [ before, File.read(path), status.exitstatus ]
  end

  {
    "екранована риска" => 'Стани `sent\|confirmed` — обидва рахуються.',
    "подвоєний бекслеш" => 'Шлях `C:\\\\logs` — дослівно.',
    "посилання на групу" => 'Заміна `\0` — дослівно.'
  }.each do |axis, prose|
    it "не міняє прози рядка: #{axis}" do
      before, after, code = regenerate { |row| "#{row[/\A\|[^|]*\|[^|]*\|[^|]*\|/]} #{prose} |\n" }

      expect(before).to include(prose)
      expect(after).to eq(before)
      expect(code).to eq(0)
    end
  end

  it "засіває рядок нової метрики, а решту не чіпає" do
    original = File.readlines(File.join(dir, doc))
    name = nil
    _, after, = regenerate { |row| (name = row[/`[^`]+`/]) && "" }

    expect(after.lines.size).to eq(original.size)
    expect(after.lines.zip(original).reject { |a, b| a == b }.flatten).to all(start_with("| #{name} |"))
  end
end
