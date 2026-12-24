# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "yaml"
require_relative "../support/repo_root"

# Обіцянки кроків, які інакше перевіряє лише справжній прогін: крок узято з YAML і виконано з підставними
# інструментами. Дім — смуга Docs, бо зміна цих воркфлоу джоби `test` не будить.
RSpec.describe "workflow step contracts" do # rubocop:disable RSpec/DescribeClass
  def workflow(name) = YAML.safe_load(File.read(REPO_ROOT.join(".github/workflows/#{name}")), aliases: true)

  # GitHub виконує `run:` як `bash -e` у робочій теці. Повертає [чи пройшов, що крок записав у вихід і надрукував].
  def run_step(script, bins: {}, files: {}, env: {})
    Dir.mktmpdir do |root|
      work = File.join(root, "work")
      bins.to_h { |name, body| [ "bin/#{name}", "#!/usr/bin/env bash\n#{body}\n" ] }
          .merge(files.transform_keys { |path| "work/#{path}" }, "out" => "").each do |path, body|
        FileUtils.mkdir_p(File.join(root, File.dirname(path)))
        File.write(File.join(root, path), body, perm: 0o755)
      end
      FileUtils.mkdir_p(work)
      out = File.join(root, "out")
      env = { "PATH" => "#{root}/bin:#{ENV.fetch('PATH')}", "GITHUB_OUTPUT" => out, **env }
      said, status = Open3.capture2e(env, "bash", "-e", "-c", script, chdir: work)
      [ status.success?, File.read(out) + said ]
    end
  end

  # `push.paths` будить воркфлоу, а внутрішній фільтр вирішує, чи щось побіжить: вужчий фільтр дає зелений
  # агрегат саме над тим файлом, заради якого воркфлоу прокинувся.
  it "judges every path that wakes the workflow" do
    unjudged = Dir[REPO_ROOT.join(".github/workflows/*.yml")].filter_map do |path|
      yaml  = workflow(File.basename(path))
      push  = (yaml["on"] || yaml[true]).then { |on| on.is_a?(Hash) ? on["push"] : nil } # YAML 1.1 читає `on:` як true
      inner = Array(yaml.dig("jobs", "changes", "steps")).filter_map { |step| step.dig("with", "filters") }.first
      next unless push&.key?("paths") && inner

      [ File.basename(path), push["paths"] - YAML.safe_load(inner).values.flatten ]
    end.to_h

    aggregate_failures do
      expect(unjudged.keys).to include("iac_scan.yml", "solidity_audit.yml", "cad_smoke.yml", "ml_smoke.yml", "in_silico_smoke.yml")
      expect(unjudged.reject { |_name, paths| paths.empty? }).to be_empty
    end
  end

  # Сканер, що валить крок на знахідці, без `always()` забирає із собою й звіт про неї: у файлі SARIF
  # причина є, а в лозі й Security tab — ні.
  it "uploads the SARIF report of every scanner that reds on a finding" do
    jobs = Dir[REPO_ROOT.join(".github/workflows/*.yml")].flat_map do |path|
      workflow(File.basename(path)).fetch("jobs").map { |id, job| [ "#{File.basename(path)} · #{id}", Array(job["steps"]) ] }
    end
    uploads = jobs.flat_map do |label, steps|
      gate = steps.index { |step| step.dig("with", "exit-code").to_s == "1" || step.dig("with", "fail-on") } or next []
      steps.drop(gate).select { |step| step["uses"].to_s.include?("upload-sarif") }
           .map { |step| [ label, step["if"], "always() && hashFiles('#{step.dig('with', 'sarif_file')}') != ''" ] }
    end

    aggregate_failures do
      expect(uploads.map(&:first)).to include("iac_scan.yml · scan", "solidity_audit.yml · slither")
      expect(uploads.reject { |_label, condition, wanted| condition == wanted }).to be_empty
    end
  end

  describe "Sec · SBOM" do
    let(:jobs) { workflow("sbom.yml").fetch("jobs") }
    let(:attach) { jobs.values.find { |job| job["steps"].any? { |step| step["run"].to_s.include?("gh release upload") } } }

    # Без `contents: write` крок дістає 403 останнім, коли все вже зібрано, і реліз лишається без SBOM. Сам
    # дозвіл не сміє дістатись джобі, де біжить чужий сканер.
    it "attaches to the release from a job that may write it and runs no third-party scanner" do
      aggregate_failures do
        expect(attach["permissions"]).to eq("contents" => "write", "actions" => "read")
        expect(attach["steps"].filter_map { |step| step["uses"] }).to all(start_with("step-security/harden-runner@"))
        expect(attach.values_at("needs", "if")).to eq([ "sbom", "${{ github.event_name == 'release' }}" ])
        expect((jobs.values - [ attach ]).map { |job| job["permissions"] }).to all(be_nil)
      end
    end

    it "uploads the very aggregate the building job produced" do
      built = jobs.dig("sbom", "steps").find { |step| step["uses"].to_s.include?("upload-artifact") }.fetch("with")
      # Розкладка артефакту — як у справжньому прогоні: вміст теки `path` лежить у ньому без самої теки.
      gh = <<~SH
        case "$1 $2" in
          "run download") [ "$3 $4 $5 $6" = "42 -n #{built['name']} -D" ] && mkdir -p "$7" && touch "$7/silken_net.cdx.json" ;;
          "release upload") [ "$3" = v9.9.9 ] && [ -f "$4" ] && echo "attached $4" ;;
        esac
      SH
      passed, said = run_step(attach["steps"].filter_map { |step| step["run"] }.join("\n"),
                              bins: { "gh" => gh }, env: { "GITHUB_RUN_ID" => "42", "GITHUB_REF_NAME" => "v9.9.9" })
      expect(passed).to be(true), said
      expect(said).to include("attached sbom/silken_net.cdx.json")
    end
  end

  describe "CI · Code — гейт канарки стека [SEC.21]" do
    let(:gate) do
      workflow("ci.yml").dig("jobs", "firmware_arm_build", "steps").find { |step| step["name"].to_s.include?("Stack-canary flag gate") }.fetch("run")
    end

    # Прапор у рядку C++ стоїть завжди: мову вмикає CMSIS-DSP, хоч C++-файлів у прошивці немає.
    def build(flags, file: "/w/firmware/hal_glue/soldier_hal_check.c")
      { "firmware/build/CMakeCache.txt" => "CMAKE_CXX_FLAGS:STRING=-fstack-protector-strong\n",
        "firmware/build/compile_commands.json" => JSON.dump([ { file:, command: "arm-none-eabi-gcc #{flags} -c #{file}" } ]) }
    end

    it "judges the commands that compile our own C, not any mention of the flag" do
      verdicts = {
        "прапор у команді"         => build("-O2 -fstack-protector-strong"),
        "лише в рядку C++"         => build("-O2"),
        "скасовано тією ж командою" => build("-fstack-protector-strong -fno-stack-protector"),
        "жодного нашого файлу"     => build("-fstack-protector-strong", file: "/w/firmware/extern/mruby/src/vm.c")
      }.transform_values { |files| run_step(gate, files:).first }

      expect(verdicts).to eq("прапор у команді" => true, "лише в рядку C++" => false,
                             "скасовано тією ж командою" => false, "жодного нашого файлу" => false)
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
