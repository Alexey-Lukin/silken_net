# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "open3"
require "rbconfig"
require "tmpdir"

# Скрипт женеться цілим процесом над тимчасовим деревом: предмет — і правило, і периметр.
# Зіпсовані слова записано escape-ами: літерал зробив би гейт червоним на власній спеці.
RSpec.describe "scripts/homoglyph_check.rb" do # rubocop:disable RSpec/DescribeClass
  def run_over(files)
    Dir.mktmpdir do |dir|
      files.each do |path, text|
        FileUtils.mkdir_p(File.join(dir, File.dirname(path)))
        File.write(File.join(dir, path), text)
      end
      out, status = Open3.capture2e(RbConfig.ruby, File.expand_path("../../scripts/homoglyph_check.rb", __dir__), chdir: dir)
      [ status.exitstatus, out ]
    end
  end

  it "називає зіпсоване слово від трьох літер, зокрема змішане навпіл, і пише справжнє" do
    words = { "бланкет" => "бл\u0061нкет", "KEYL" => "\u041A\u0415YL", "TRL" => "\u0422RL", "SEC" => "S\u0415C",
              "TOP" => "\u0422OP", "INF" => "\u0406NF", "API" => "AP\u0406", "Івано" => "\u0049вано" }
    status, out = run_over("docs/a.md" => words.values.join("\n"))

    expect(out).to include(*words.map { |real, corrupt| "#{corrupt}  →  #{real} " })
    expect(status).to eq(1)
  end

  # Ціле чуже стебло має літеру без двійника — цим навмисний гібрид і відрізняється від описки.
  # Абревіатура може її не мати, тож закінчення до неї пишуть через дефіс.
  it "мовчить на навмисних гібридах корпусу" do
    expect(run_over("docs/a.md" => "callerів guardами legalізовано specмапу API-шний\n").first).to eq(0)
  end

  it "не читає вкладених робочих копій" do
    status, out = run_over("docs/a.md" => "чисто\n", ".claude/worktrees/old/docs/a.md" => "бл\u0061нкет\n")

    expect(out).to include("(1 files)")
    expect(status).to eq(0)
  end
end
