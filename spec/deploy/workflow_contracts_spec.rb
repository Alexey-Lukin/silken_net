# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "spec_helper"
require "open3"
require "tmpdir"
require "yaml"
require_relative "../support/repo_root"

# Обіцянки кроків, які інакше перевіряє лише справжній прогін: крок узято з YAML і виконано з підставними
# інструментами. Дім — смуга Docs, бо зміна цих воркфлоу джоби `test` не будить.
RSpec.describe "workflow step contracts" do # rubocop:disable RSpec/DescribeClass
  def workflow(name) = YAML.safe_load(File.read(REPO_ROOT.join(".github/workflows/#{name}")), aliases: true)

  # GitHub виконує `run:` як `bash -e`. Повертає [чи пройшов, що крок записав у вихід і надрукував].
  def run_step(script, bins: {})
    Dir.mktmpdir do |dir|
      bins.each do |name, body|
        File.write(File.join(dir, name), "#!/usr/bin/env bash\n#{body}\n")
        File.chmod(0o755, File.join(dir, name))
      end
      out = File.join(dir, "out")
      File.write(out, "")
      said, status = Open3.capture2e({ "PATH" => "#{dir}:#{ENV.fetch('PATH')}", "GITHUB_OUTPUT" => out }, "bash", "-e", "-c", script)
      [ status.success?, File.read(out) + said ]
    end
  end

  describe "Ops · TF Drift" do
    let(:plan) { workflow("terraform_drift.yml").dig("jobs", "drift", "steps").find { |step| step["id"] == "plan" }.fetch("run") }

    # 0 — дрейфу немає, 2 — дрейф, його судить наступний крок. Решта означає, що плану не було, і зелений
    # крок казав би «дрейфу немає» про те, чого не міряли.
    it "takes only 0 and 2 for a finished plan" do
      passed = [ 0, 1, 2, 11, 137, 143 ].to_h do |code|
        [ code, run_step(plan, bins: { "terraform" => "[ \"$1\" != plan ] || exit #{code}" }).first ]
      end
      expect(passed).to eq(0 => true, 1 => false, 2 => true, 11 => false, 137 => false, 143 => false)
    end

    it "hands the drift verdict to the next step" do
      _passed, said = run_step(plan, bins: { "terraform" => "[ \"$1\" != plan ] || exit 2" })
      expect(said).to include("exitcode=2")
    end
  end
end
