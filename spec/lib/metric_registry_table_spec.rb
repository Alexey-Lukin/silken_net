# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "open3"
require "rbconfig"
require "tmpdir"

# Регенератор женеться з `--write` над КОПІЄЮ дерева: шлях доку він виводить від себе самого.
RSpec.describe "scripts/metric_registry_table.rb" do # rubocop:disable RSpec/DescribeClass
  let(:root) { File.expand_path("../..", __dir__) }
  let(:dir) { Dir.mktmpdir("metric-table") }
  let(:script) { "scripts/metric_registry_table.rb" }
  let(:doc) { "docs/06_03_Prometheus_Observability.md" }
  let(:metric) { "silkennet_rate_limit_store_errors_total" }

  before do
    [ script, doc, "config/initializers/prometheus.rb" ].each do |rel|
      FileUtils.mkdir_p(File.join(dir, File.dirname(rel)))
      FileUtils.cp(File.join(root, rel), File.join(dir, rel))
    end
  end

  after { FileUtils.remove_entry(dir) }

  # Править док копії й повертає [текст до прогону, текст після, код виходу].
  def regenerate
    path = File.join(dir, doc)
    before = yield(File.read(path))
    File.write(path, before)
    _out, status = Open3.capture2e(RbConfig.ruby, File.join(dir, script), "--write", chdir: dir)
    [ before, File.read(path), status.exitstatus ]
  end

  def with_prose(text, prose) = text.sub(/^(\| `#{metric}` \|[^|]*\|[^|]*\| ).*$/) { "#{Regexp.last_match(1)}#{prose} |" }

  {
    "екранована риска" => 'Стани `sent\|confirmed` — обидва рахуються.',
    "подвоєний бекслеш" => 'Шлях `C:\\\\logs` — дослівно.',
    "посилання на групу" => 'Заміна `\0` — дослівно.'
  }.each do |axis, prose|
    it "не міняє прози рядка: #{axis}" do
      before, after, code = regenerate { |text| with_prose(text, prose) }

      expect(before).to include(prose)
      expect(after).to eq(before)
      expect(code).to eq(0)
    end
  end

  it "засіває рядок нової метрики, а решту не чіпає" do
    original = File.read(File.join(dir, doc))
    _, after, = regenerate { |text| text.sub(/^\| `#{metric}` .*\n/, "") }

    expect(after.lines.grep(/#{metric}/).size).to eq(original.lines.grep(/#{metric}/).size)
    expect(after.lines.grep_v(/^\| `#{metric}` /)).to eq(original.lines.grep_v(/^\| `#{metric}` /))
  end
end
