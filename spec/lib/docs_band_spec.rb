# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../../scripts/spdx_headers"

# Смуга женеться цілим процесом у тимчасовому репо: її ліхтар судить робоче дерево, а не код.
RSpec.describe "scripts/docs_band.rb — ліхтар незастейджених файлів" do # rubocop:disable RSpec/DescribeClass
  let(:dir) { Dir.mktmpdir("docs-band") }
  let(:env) { { "GIT_DIR" => nil, "GIT_WORK_TREE" => nil, "GIT_INDEX_FILE" => nil } }

  before do
    write(".github/workflows/docs.yml", "jobs:\n  docs_check:\n    steps:\n      - run: ruby -v\n")
    %w[docs_band.rb spdx_headers.rb].each do |script|
      write("scripts/#{script}", File.read(File.expand_path("../../scripts/#{script}", __dir__)))
    end
    [ %w[init --quiet], %w[add -A] ].each { |args| Open3.capture2e(env, "git", "-C", dir, *args) }
  end

  after { FileUtils.remove_entry(dir) }

  def write(rel, text)
    FileUtils.mkdir_p(File.join(dir, File.dirname(rel)))
    File.write(File.join(dir, rel), text)
  end

  # [скільки файлів названо, перші з них] — перелік у виводі смуги обрізаний, число повне.
  def reported
    out, = Open3.capture2e(env, RbConfig.ruby, File.join(dir, "scripts/docs_band.rb"), "--list")
    [ out[/docs_band: (\d+) untracked/, 1].to_i, out.lines.filter_map { |l| l[/\A  \? (.+)$/, 1] } ]
  end

  # SPDX-гейт читає індекс, тож новий файл у БУДЬ-ЯКІЙ його теці смуга мусить назвати сама.
  it "бачить новий файл у кожній теці, яку судить SPDX-гейт" do
    files = SpdxHeaders::ALLOW.map { |prefix, exts, _| "#{prefix}probe#{exts.first}" }
    files.each { |rel| write(rel, "x\n") }

    expect(reported.first).to eq(files.size)
  end

  it "називає нову міграцію" do
    write("db/migrate/20261225000000_add_probe.rb", "x\n")

    expect(reported).to eq([ 1, [ "db/migrate/20261225000000_add_probe.rb" ] ])
  end

  it "називає файл із кирилицею в імені" do
    write("docs/чернетка.md", "x\n")

    expect(reported).to eq([ 1, [ "docs/чернетка.md" ] ])
  end

  # Такий файл той самий гейт червонить теж: ліцензії для теки ніхто не вирішив.
  it "називає джерельний файл у теці, якої SPDX-гейт не знає" do
    write("notes/x.rb", "x\n")

    expect(reported).to eq([ 1, [ "notes/x.rb" ] ])
  end

  it "називає в такій теці й маніфест пакета — його заяву про ліцензію гейт звіряє з картою" do
    write("notes/package.json", "{ \"license\": \"MIT\" }\n")

    expect(reported).to eq([ 1, [ "notes/package.json" ] ])
  end

  it "називає новий вендорений файл — його інвентар теж читає індекс" do
    write("vendor/javascript/probe.js", "x\n")

    expect(reported).to eq([ 1, [ "vendor/javascript/probe.js" ] ])
  end

  it "мовчить про файл, якого не судить жоден крок" do
    write("notes/x.txt", "x\n")

    expect(reported).to eq([ 0, [] ])
  end
end
