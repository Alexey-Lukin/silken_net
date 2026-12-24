# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"
require "yaml"
require "open3"
require "tmpdir"

# [INF.9] The canopy deploy-relevance detector must diff against what canopy is RUNNING,
# never against a single commit. Measured 2026-09-02: `gh api commits/${HEAD_SHA}` listed the
# files of the push's LAST commit only, so a four-commit push ending in a docs commit reported
# "No deploy-relevant files changed" and skipped a deploy that carried a secrets-parser fix —
# `Deploy · Canopy` green, nothing deployed, and no gate saw it because the skip is the
# workflow's own happy path. The base is now the head SHA of the newest run whose
# `Kamal Deploy (Canopy)` job succeeded, compared through the compare API.
#
# 🔒 Declared ceiling: the INF.9 examples read the step's SCRIPT — they pin the shape of the
# question (base = last successful deploy, range diff, no single-commit read), not that GitHub
# answers it correctly; that half is measured by the next multi-commit push. The Фаза ∅ block
# below RUNS the script against a fake `gh`, so it proves the branch logic, never the real API —
# the fake answers one call form (raw media type, this repo path) and nothing else. For the
# production twin the job wiring is asserted as YAML: that GitHub skips the jobs behind a skipped
# `needs:` is its documented behaviour, unmeasured until a release meets a stopped stack. Twin
# parity is parity on the postures listed here, not a proof the two scripts agree everywhere.
RSpec.describe "canopy deploy-relevance base [INF.9]" do # rubocop:disable RSpec/DescribeClass
  let(:changes) do
    YAML.safe_load(File.read(Rails.root.join(".github/workflows/deploy.yml")), aliases: true).dig("jobs", "changes")
  end
  let(:decide) { changes.fetch("steps").find { |step| step["id"] == "decide" }.fetch("run") }

  it "diffs the push RANGE against the last SUCCESSFUL canopy deploy, never a single commit" do
    aggregate_failures do
      expect(decide).to include('select(.name == "Kamal Deploy (Canopy)" and .conclusion == "success")')
      expect(decide).to include("compare/${BASE}...${HEAD_SHA}")
      # the CALL form, not the word — the step's own comment names the retired form as history
      expect(decide).not_to match(%r{gh api "[^"]*/commits/\$\{HEAD_SHA\}"})
    end
  end

  it "deploys on every ambiguity (no base · API failure · capped file list)" do
    aggregate_failures do
      expect(decide).to include("No previous successful canopy deploy found")
      expect(decide).to include("Could not diff")
      expect(decide).to include("-ge 300")
    end
  end

  it "reads a real decide script (non-vacuity)" do
    expect(decide.lines.size).to be > 25
  end

  # Зелений PR-прогін ручиться лише за діф свого PR; вердикт про дерево main несе тільки push-прогін.
  # Дослівно, бо `||` на місці `&&` лишає обидва порівняння в умові, а деплой будить і червоний прогін.
  it "wakes after CI only for a green PUSH run" do
    expect(changes.fetch("if")).to eq(
      "${{ github.event_name == 'workflow_dispatch' || " \
      "(github.event.workflow_run.conclusion == 'success' && github.event.workflow_run.event == 'push') }}"
    )
  end

  # ⏳ [Фаза ∅ · амана, 2026-09-19] A stopped stack skips the deploy only BEFORE its review date;
  # after it — or with no date — the red must come back. Runs the REAL step with a fake `gh` on
  # PATH (posture from a fixture, every other API call empty ⇒ "no base" ⇒ deploy=true), so a
  # skip that loses its term fails here, not silently on the day the stack should have been re-asked.
  describe "Фаза ∅ posture gate (runs the step)" do
    # The fake `gh` serves the posture ONLY to the call form the real API needs — the raw media
    # type (without it GitHub answers base64 JSON and the gate reads nothing) on this repo's
    # path, header BEFORE path as both steps write it (a reorder of the real call must be taught
    # here, or the examples go red on a correct script); `gh_exit` emulates an API failure, where
    # gh prints the error body and exits non-zero.
    # The step must END successfully: a script that writes its verdict and then dies is a red,
    # skipped chain on GitHub, whatever GITHUB_OUTPUT holds.
    def run_step(script, posture, gh_exit: 0, tip: "abc")
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "posture"), posture)
        gh = File.join(dir, "gh")
        File.write(gh, <<~SH)
          #!/usr/bin/env bash
          case "$*" in
            *application/vnd.github.raw*repos/o/r/contents/terraform/posture.auto.tfvars*) cat "#{dir}/posture"; exit #{gh_exit} ;;
          esac
        SH
        File.chmod(0o755, gh)
        out = File.join(dir, "out")
        script = script.gsub("${{ github.event_name }}", "workflow_run").gsub("${{ github.repository }}", "o/r")
        env = { "PATH" => "#{dir}:#{ENV.fetch('PATH')}", "GITHUB_OUTPUT" => out, "GITHUB_SHA" => tip, "HEAD_SHA" => "abc", "GH_TOKEN" => "x" }
        stdout, status = Open3.capture2e(env, "bash", "-e", "-c", script)
        expect(status).to be_success, "the step exited #{status.exitstatus}:\n#{stdout}"
        [ File.read(out), stdout ]
      end
    end

    def run_decide(posture) = run_step(decide, posture)

    let(:today) { Time.now.utc.strftime("%F") }

    let(:stopped) { %(db_activation_policy   = "NEVER"\ncompute_desired_status = "TERMINATED"\n) }

    it "skips before the review date, deploys (and warns) on or after it, and never skips without one" do
      aggregate_failures do
        skipped, notice, = run_decide(%(#{stopped}duty_cycle_review_by = "2999-12-31"\n))
        expect(skipped).to eq("deploy=false\n")
        expect(notice).to include("Фаза ∅")

        expired, warning, = run_decide(%(#{stopped}duty_cycle_review_by = "2000-01-01"\n))
        expect(expired).to eq("deploy=true\n")
        expect(warning).to include("::warning::")

        expect(run_decide(stopped).first).to eq("deploy=true\n")
        expect(run_decide(%(compute_desired_status = "RUNNING"\n)).first).to eq("deploy=true\n")
        # ON the review date the red is already back; a malformed date is no date (compared as
        # a string, "2999-1-1" would have kept the skip alive); an API failure must not kill the step
        expect(run_decide(%(#{stopped}duty_cycle_review_by = "#{today}"\n)).first).to eq("deploy=true\n")
        expect(run_decide(%(#{stopped}duty_cycle_review_by = "2999-1-1"\n)).first).to eq("deploy=true\n")
        expect(run_step(decide, %({"message":"Not Found"}\n), gh_exit: 1).first).to eq("deploy=true\n")
      end
    end

    # Checkout без ref везе вершину main (GITHUB_SHA), а CI судив HEAD_SHA: поки він біг, main міг піти
    # вперед. Постава судиться першою, щоб її попередження про минулий строк не ховалось за цим пропуском.
    it "deploys only the commit CI judged — a tip that moved on waits for its own CI" do
      aggregate_failures do
        running = %(compute_desired_status = "RUNNING"\n)
        expect(run_step(decide, running, tip: "abc").first).to eq("deploy=true\n")
        expect(run_step(decide, running, tip: "def").first).to eq("deploy=false\n")

        verdict, said = run_step(decide, %(#{stopped}duty_cycle_review_by = "2000-01-01"\n), tip: "def")
        expect(verdict).to eq("deploy=false\n")
        expect(said).to include("::warning::Фаза ∅")
      end
    end

    it "reads the SAME variable terraform declares and the posture file sets" do
      aggregate_failures do
        expect(decide).to include("duty_cycle_review_by")
        expect(File.read(Rails.root.join("terraform/variables.tf"))).to include('variable "duty_cycle_review_by"')
        expect(File.read(Rails.root.join("terraform/posture.auto.tfvars"))).to match(/^duty_cycle_review_by\s*=/)
      end
    end

    # [DEPLOY-1, 2026-12-03] `Deploy · Production` carries the same gate as its own first job, and
    # a copy with no shared home diverges silently (the class `deploy_workflow_parity_spec` exists
    # for) — so the twin is RUN on the same postures, not compared as text. What it buys and where
    # it stops (a tag older than the gate runs its own, gate-less file) — the job's comment. What
    # differs from canopy on purpose is asserted below as structure.
    describe "the production twin" do
      let(:production) do
        YAML.safe_load(File.read(Rails.root.join(".github/workflows/deploy-production.yml")), aliases: true)
      end
      let(:jobs) { production.fetch("jobs") }
      let(:production_decide) do
        jobs.dig("posture", "steps").find { |step| step["id"] == "decide" }.fetch("run")
      end

      it "skips before the review date, deploys (and warns) on or after it, and never skips without one" do
        aggregate_failures do
          skipped, notice = run_step(production_decide, %(#{stopped}duty_cycle_review_by = "2999-12-31"\n))
          expect(skipped).to eq("deploy=false\n")
          expect(notice).to include("Фаза ∅")

          expired, warning = run_step(production_decide, %(#{stopped}duty_cycle_review_by = "2000-01-01"\n))
          expect(expired).to eq("deploy=true\n")
          expect(warning).to include("::warning::")

          expect(run_step(production_decide, stopped).first).to eq("deploy=true\n")
          expect(run_step(production_decide, %(compute_desired_status = "RUNNING"\n)).first).to eq("deploy=true\n")
          expect(run_step(production_decide, %(#{stopped}duty_cycle_review_by = "#{today}"\n)).first).to eq("deploy=true\n")
          expect(run_step(production_decide, %(#{stopped}duty_cycle_review_by = "2999-1-1"\n)).first).to eq("deploy=true\n")
        end
      end

      it "deploys — and says so — when the posture cannot be read" do
        aggregate_failures do
          # API failure: gh prints the error body and exits non-zero; the step must survive it
          verdict, said = run_step(production_decide, %({"message":"Not Found","status":"404"}\n), gh_exit: 1)
          expect(verdict).to eq("deploy=true\n")
          expect(said).to include("::warning::").and include("UNGATED")
          # a readable posture leaves no such warning behind
          expect(run_step(production_decide, %(compute_desired_status = "RUNNING"\n)).last).not_to include("UNGATED")
        end
      end

      it "stands BEFORE the Environment, and every other job hangs off its verdict" do
        reaches_gate = ->(name) { name == "posture" || Array(jobs.dig(name, "needs")).any? { |need| reaches_gate.call(need) } }
        aggregate_failures do
          # the wait-timer fires per job that references the Environment — the gate must not be one
          expect(jobs.fetch("posture")).not_to have_key("environment")
          # a renamed or unmapped output reads as '' downstream; pin the mapping itself
          expect(jobs.dig("posture", "outputs")).to eq("deploy" => "${{ steps.decide.outputs.deploy }}")
          # an empty output DEPLOYS, so nothing may skip or soften the step that writes it: the gate
          # job and its `decide` step carry exactly these keys — no `if:`, no `continue-on-error:`,
          # no `environment:`, and an env that cannot smuggle the event in
          expect(jobs.fetch("posture").keys).to contain_exactly("name", "runs-on", "outputs", "steps")
          gate_step = jobs.dig("posture", "steps").find { |step| step["id"] == "decide" }
          expect(gate_step.keys).to contain_exactly("name", "id", "env", "run")
          expect(gate_step.fetch("env")).to eq("GH_TOKEN" => "${{ secrets.GITHUB_TOKEN }}")
          expect(jobs.keys.reject { |name| reaches_gate.call(name) }).to be_empty
          # 🔒 The WHOLE set of job conditions, verbatim: only an explicit 'false' may skip a release
          # (a lost output must deploy), no status function may run a job behind a skipped gate, and
          # no event or input may reopen the chain — a new `if:` is a deliberate edit of this line.
          expect(jobs.transform_values { |job| job["if"] }.compact).to eq(
            "verify-secrets" => "${{ needs.posture.outputs.deploy != 'false' }}",
            "coap-smoke"     => "${{ vars.PRODUCTION_COAP_HOST != '' }}"
          )
        end
      end

      it "has no dispatch bypass and reads the default branch, never the release ref" do
        aggregate_failures do
          expect(production_decide).not_to include("github.event_name")
          expect(production_decide).not_to include("ref=")
        end
      end

      it "reads a real production gate (non-vacuity)" do
        expect(production_decide.lines.size).to be > 8
      end

      # Реліз і dispatch вердикту CI не несуть, тож production питає його сам — про той коміт, який везе.
      describe "the CI verdict on the shipped commit" do
        let(:posture_steps) { jobs.dig("posture", "steps") }
        let(:ci_step) { posture_steps.find { |step| step["run"].to_s.include?("ci.yml") } }

        # Підставний `gh` знає лише зелені push-прогони названих комітів і відповідає на одну форму запиту.
        def run_ci_step(green: [], gh_exit: 0)
          Dir.mktmpdir do |dir|
            gh = File.join(dir, "gh")
            File.write(gh, <<~SH)
              #!/usr/bin/env bash
              [ #{gh_exit} -eq 0 ] || { echo '{"message":"Not Found"}'; exit #{gh_exit}; }
              runs='{"workflow_runs":[]}'
              for sha in #{green.join(' ')}; do
                [[ "$2" == "repos/o/r/actions/workflows/ci.yml/runs?head_sha=$sha&event=push&status=success"* ]] && runs='{"workflow_runs":[{"id":7}]}'
              done
              jq -r "$4" <<<"$runs"
            SH
            File.chmod(0o755, gh)
            env = { "PATH" => "#{dir}:#{ENV.fetch('PATH')}", "GITHUB_SHA" => "abc", "GH_TOKEN" => "x" }
            script = ci_step.fetch("run").gsub("${{ github.repository }}", "o/r")
            Open3.capture2e(env, "bash", "-e", "-c", script)
          end
        end

        it "lets a commit through only on its own green push run" do
          aggregate_failures do
            expect(run_ci_step(green: %w[abc]).last).to be_success
            [ run_ci_step(green: %w[def]), run_ci_step, run_ci_step(gh_exit: 1) ].each do |said, status|
              expect(status).not_to be_success
              expect(said).to include("::error::").and include("abc")
            end
          end
        end

        it "stands after the posture verdict, and only that verdict may skip it" do
          aggregate_failures do
            expect(posture_steps.index(ci_step)).to be > posture_steps.index { |step| step["id"] == "decide" }
            expect(ci_step.keys).to contain_exactly("name", "if", "env", "run")
            expect(ci_step["if"]).to eq("${{ steps.decide.outputs.deploy != 'false' }}")
          end
        end
      end
    end
  end
end
