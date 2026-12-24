# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "spec_helper"
require "json"
require "open3"
require "tmpdir"
require "yaml"
require_relative "../support/repo_root"

# База діфу `CI · Code` на пуші в main — голова останнього ЗЕЛЕНОГО прогону, не попередній пуш.
# Дзеркало GHCR і canopy-деплой читають зелений агрегат як вердикт про все дерево, а він судив один
# пуш: документний коміт після червоного (чи після витісненого з черги) пропускав усі джоби, зеленів
# і відчиняв публікацію коду, на якому перевірка впала. Сусіди тієї ж осі — `deploy_relevance_base_spec`
# і `mirror_relevance_base_spec`.
#
# 🔒 Стеля: крок виконується проти підставного `gh`, який фільтрує прогони так, як описує API; що сама
# дія paths-filter судить діапазон від поданого SHA, прочитано в її коді на запіненому SHA, не тут.
RSpec.describe "CI push-diff base" do # rubocop:disable RSpec/DescribeClass
  let(:changes) do
    YAML.safe_load(File.read(REPO_ROOT.join(".github/workflows/ci.yml")), aliases: true).dig("jobs", "changes")
  end
  let(:steps)  { changes.fetch("steps") }
  let(:base)   { steps.find { |step| step["id"] == "base" } }
  let(:filter) { steps.find { |step| step["id"] == "filter" } }

  def run_entry(sha, conclusion, event: "push", branch: "main")
    { head_sha: sha * 40, head_branch: branch, event:, conclusion:, status: conclusion ? "completed" : "in_progress" }
  end

  # `runs` — від найновішого, як віддає API; `gh_exit` — збій API, де gh друкує тіло помилки.
  def run_base(runs, gh_exit: 0)
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "runs.json"), JSON.dump(runs))
      gh = File.join(dir, "gh")
      File.write(gh, <<~SH)
        #!/usr/bin/env bash
        [ #{gh_exit} -eq 0 ] || { echo '{"message":"Not Found"}'; exit #{gh_exit}; }
        [[ "$1" == api && "$2" == repos/o/r/actions/workflows/ci.yml/runs\\?* && "$3" == -q ]] || exit 64
        query="&${2#*\\?}&"
        param() { local rest="${query#*&$1=}"; [ "$rest" = "$query" ] || echo "${rest%%&*}"; }
        jq --arg b "$(param branch)" --arg e "$(param event)" --arg s "$(param status)" --arg n "$(param per_page)" '
          {workflow_runs: [.[] | select(($b == "" or .head_branch == $b) and ($e == "" or .event == $e)
                                        and ($s == "" or .status == $s or .conclusion == $s))][:($n | tonumber? // 30)]}
        ' "#{dir}/runs.json" | jq -r "$4"
      SH
      File.chmod(0o755, gh)
      out = File.join(dir, "out")
      File.write(out, "")
      env = { "PATH" => "#{dir}:#{ENV.fetch('PATH')}", "GITHUB_OUTPUT" => out, "GITHUB_REPOSITORY" => "o/r", "GH_TOKEN" => "x" }
      said, status = Open3.capture2e(env, "bash", "-e", "-c", base.fetch("run"))
      expect(status).to be_success, "the step exited #{status.exitstatus}:\n#{said}"
      [ File.read(out), said ]
    end
  end

  it "takes the head of the last green push run, past a red one, a displaced one and a foreign one" do
    this_run  = run_entry("c", nil)
    red       = run_entry("b", "failure")
    displaced = run_entry("d", "cancelled")
    fork_pr   = run_entry("e", "success", event: "pull_request")
    green     = run_entry("a", "success")
    older     = run_entry("f", "success")

    aggregate_failures do
      expect(run_base([ this_run, red, green, older ]).first).to eq("sha=#{'a' * 40}\n")
      expect(run_base([ this_run, displaced, green, older ]).first).to eq("sha=#{'a' * 40}\n")
      expect(run_base([ this_run, fork_pr, green ]).first).to eq("sha=#{'a' * 40}\n")
    end
  end

  it "names no base — and says so — when nothing is green or the API is silent" do
    aggregate_failures do
      [ run_base([ run_entry("c", nil), run_entry("b", "failure") ]), run_base([]), run_base([], gh_exit: 1) ].each do |out, said|
        expect(out).to eq("")
        expect(said).to include("::warning::")
      end
    end
  end

  it "hands that base to the filter, and without one judges everything" do
    names = YAML.safe_load(filter.dig("with", "filters")).keys
    aggregate_failures do
      expect(steps.index(base)).to be < steps.index(filter)
      expect(base["if"]).to eq("${{ github.event_name == 'push' }}")
      expect(filter.dig("with", "base")).to eq("${{ steps.base.outputs.sha }}")
      # Без бази фільтр не біжить: порожня `base` тихо повернула б діф одного пуша, а 40 нулів —
      # порівняння main із самим собою, тобто пропуск усього.
      expect(filter["if"]).to eq("${{ github.event_name != 'push' || steps.base.outputs.sha != '' }}")
      expect(changes.fetch("outputs")).to eq(names.to_h { |name| [ name, "${{ steps.filter.outputs.#{name} || 'true' }}" ] })
      expect(names.size).to be > 5
    end
  end
end
