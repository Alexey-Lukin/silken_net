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

  it "не читає вкладених робочих копій" do
    status, out = run_over("docs/a.md" => "чисто\n", ".claude/worktrees/old/docs/a.md" => "бл\u0061нкет\n")

    expect(out).to include("(1 files)")
    expect(status).to eq(0)
  end
end
