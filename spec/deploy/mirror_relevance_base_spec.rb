# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"
require "yaml"
require "open3"
require "tmpdir"

# [INF.17] The GHCR mirror's change detector must diff against what the registry HOLDS, never
# against a single commit. Measured 2026-09-03: `gh api commits/${HEAD_SHA}` listed the files of
# the push's LAST commit only, so the commit canopy went live on (6dd6f6e) never got its `sha-`
# tag and the anchor daemon pin had nothing to point at — the same axis deploy.yml closed on
# 2026-09-02 [INF.9]. The base is now the head SHA of the newest run whose `Build & Push to GHCR`
# job succeeded, compared through the compare API.
#
# 🔒 Declared ceiling: the base examples read the step's SCRIPT — they pin the shape of the question
# (base = last successful mirror, range diff, no single-commit read), not that GitHub answers
# it correctly; that half is measured by the next multi-commit push. The judged-commit example RUNS
# the step against a `gh` that answers nothing.
RSpec.describe "GHCR mirror relevance base [INF.17]" do # rubocop:disable RSpec/DescribeClass
  let(:changes) do
    YAML.safe_load(File.read(Rails.root.join(".github/workflows/mirror-ghcr.yml")), aliases: true).dig("jobs", "changes")
  end
  let(:decide) { changes.fetch("steps").find { |step| step["id"] == "decide" }.fetch("run") }

  # Порожня відповідь `gh` = «дзеркала ще не було», тобто за рівних SHA крок каже build=true.
  def run_decide(tip:, judged:)
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "gh"), "#!/usr/bin/env bash\n")
      File.chmod(0o755, File.join(dir, "gh"))
      out = File.join(dir, "out")
      env = { "PATH" => "#{dir}:#{ENV.fetch('PATH')}", "GITHUB_OUTPUT" => out, "GITHUB_SHA" => tip, "HEAD_SHA" => judged, "GH_TOKEN" => "x" }
      script = decide.gsub("${{ github.event_name }}", "workflow_run").gsub("${{ github.repository }}", "o/r")
      said, status = Open3.capture2e(env, "bash", "-e", "-c", script)
      expect(status).to be_success, "the step exited #{status.exitstatus}:\n#{said}"
      File.read(out)
    end
  end

  it "diffs the push RANGE against the last SUCCESSFUL mirror, never a single commit" do
    aggregate_failures do
      expect(decide).to include('select(.name == "Build & Push to GHCR" and .conclusion == "success")')
      expect(decide).to include("compare/${BASE}...${HEAD_SHA}")
      # the CALL form, not the word — the step's own comment names the retired form as history
      expect(decide).not_to match(%r{gh api "[^"]*/commits/\$\{HEAD_SHA\}"})
    end
  end

  it "builds on every ambiguity (no base · API failure · capped file list)" do
    aggregate_failures do
      expect(decide).to include("No previous successful GHCR mirror found")
      expect(decide).to include("Could not diff")
      expect(decide).to include("-ge 300")
    end
  end

  # Checkout без ref збирає вершину main (GITHUB_SHA), а CI судив HEAD_SHA: поки він біг, main міг піти
  # вперед, і тоді назовні йшов би коміт, чий CI ще біжить.
  it "publishes only the commit CI judged — a tip that moved on waits for its own CI" do
    aggregate_failures do
      expect(run_decide(tip: "abc", judged: "abc")).to eq("build=true\n")
      expect(run_decide(tip: "def", judged: "abc")).to eq("build=false\n")
    end
  end

  # Зелений PR-прогін ручиться лише за діф свого PR; вердикт про дерево main несе тільки push-прогін.
  # Дослівно, бо `||` на місці `&&` лишає обидва порівняння в умові, а дзеркало будить і червоний прогін.
  it "wakes after CI only for a green PUSH run" do
    expect(changes.fetch("if")).to eq(
      "github.event_name == 'workflow_dispatch' || github.event_name == 'release' || " \
      "(github.event_name == 'workflow_run' && github.event.workflow_run.conclusion == 'success' && " \
      "github.event.workflow_run.event == 'push')"
    )
  end

  it "reads a real decide script (non-vacuity)" do
    expect(decide.lines.size).to be > 25
  end
end
