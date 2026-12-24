# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "open3"
require "rbconfig"
require "tmpdir"
require "yaml"
require_relative "../support/repo_root"

# Сканер мусить судити кожну форму запису, яку приймають Kamal і Dotenv, а не лише звичну: ключ підпису під
# аліасом чи літерал у плоскому env інакше їхав би в публічне репо із зеленим підсумком. Приклади мутують
# живі маніфести в тимчасовому дереві й проганяють сам скрипт — голим ruby, як у CI та pre-push.
RSpec.describe "deploy_secret_scan: every form Kamal accepts" do # rubocop:disable RSpec/DescribeClass
  let(:subjects) do
    %w[config/deploy.yml config/deploy.canopy.yml .kamal/secrets-common .kamal/secrets.canopy
       terraform/compute.tf .dockerignore .gitignore]
  end

  def scan
    Dir.mktmpdir do |dir|
      subjects.each do |path|
        FileUtils.mkdir_p(File.join(dir, File.dirname(path)))
        FileUtils.cp(REPO_ROOT.join(path), File.join(dir, path))
      end
      yield dir if block_given?
      out, status = Open3.capture2e({ "RUBYOPT" => nil, "BUNDLE_GEMFILE" => nil }, RbConfig.ruby,
                                    REPO_ROOT.join("scripts/deploy_secret_scan.rb").to_s, chdir: dir)
      [ status.success?, out ]
    end
  end

  def scan_manifest
    scan do |dir|
      path = File.join(dir, "config/deploy.yml")
      File.write(path, YAML.safe_load_file(path).tap { |cfg| yield cfg }.to_yaml)
    end
  end

  def scan_secrets(line) = scan { |dir| File.write(File.join(dir, ".kamal/secrets-common"), "#{line}\n", mode: "a") }

  it "passes the live tree and counts its subjects" do
    clean, said = scan
    expect(clean).to be(true), said
    expect(said[/(\d+) secret-named vars/, 1].to_i).to be > 20
  end

  it "sees the signing key under an alias, in a role and behind a tag" do
    aliased = "ANCHOR_KEY:ETHEREUM_ANCHOR_PRIVATE_KEY"
    aggregate_failures do
      [
        scan_manifest { |cfg| cfg["env"]["secret"] << aliased },
        scan_manifest { |cfg| cfg["servers"]["web"]["env"] = { "secret" => [ aliased ] } },
        scan_manifest { |cfg| cfg["env"]["tags"] = { "web" => { "secret" => %w[ETHEREUM_ANCHOR_PRIVATE_KEY] } } }
      ].each do |clean, said|
        expect(clean).to be(false)
        expect(said).to include("signing set [\"ETHEREUM_ANCHOR_PRIVATE_KEY\"]")
      end
    end
  end

  it "sees a literal in a flat env block, on a role and on a tag" do
    aggregate_failures do
      [
        scan_manifest { |cfg| cfg["servers"]["web"]["env"] = { "SMTP_PASSWORD" => "a-real-value" } },
        scan_manifest { |cfg| cfg["env"]["tags"] = { "web" => { "SMTP_PASSWORD" => "a-real-value" } } }
      ].each do |clean, said|
        expect(clean).to be(false)
        expect(said).to include("SMTP_PASSWORD carries a non-placeholder literal")
      end
    end
  end

  it "sees a literal in every assignment form Dotenv reads" do
    aggregate_failures do
      [ "X_TOKEN=a-real-value", "export X_TOKEN=a-real-value", "X_TOKEN = a-real-value", "X_TOKEN: a-real-value" ].each do |line|
        clean, said = scan_secrets(line)
        expect(clean).to be(false), "#{line.inspect} passed"
        expect(said).to include("X_TOKEN carries a non-reference literal")
      end
    end
  end

  it "refuses a line it cannot read instead of skipping it" do
    aggregate_failures do
      [ "x_token=a-real-value", "export X_TOKEN", "X_TOKEN" ].each do |line|
        clean, said = scan_secrets(line)
        expect(clean).to be(false), "#{line.inspect} passed"
        expect(said).to include(".kamal/secrets-common: unreadable line")
      end
    end
  end

  it "accepts a reference whatever form carries it" do
    aggregate_failures do
      [ "export X_TOKEN=$X_TOKEN", "X_TOKEN = $X_TOKEN" ].each { |line| expect(scan_secrets(line).first).to be(true), line }
    end
  end
end
