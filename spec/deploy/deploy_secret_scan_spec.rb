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

  def scan_secrets(line, file: ".kamal/secrets-common") = scan { |dir| File.write(File.join(dir, file), "#{line}\n", mode: "a") }

  # Гучна форма overlay — як у живому `.kamal/secrets.canopy`.
  def loud(var, twin: "CANOPY_#{var}", marker: "#{twin}_NOT_SET") = %(#{var}=$(printf '%s' "\\${#{twin}:-#{marker}}"))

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
        expect(said).to include("X_TOKEN must be exactly")
      end
    end
  end

  # Інваріант B судить імена, тож рядок файлу секретів не сміє міняти імʼя: під чужим ключ підпису дістався б
  # усім ролям. Усе після посилання — літерал, і секретом є кожен рядок, а не лише названий знайомим суфіксом.
  it "accepts a secrets line only when it reads its own variable and nothing else" do
    foreign = {
      ".kamal/secrets-common" => [
        "ANCHOR_KEY=$ETHEREUM_ANCHOR_PRIVATE_KEY", "ANCHOR_SIGNER=${ETHEREUM_ANCHOR_PRIVATE_KEY}",
        "X_TOKEN=${X_TOKEN}a-real-value", "X_TOKEN=$X_TOKEN:a-real-value", "X_TOKEN=${X_TOKEN:-a-real-value}",
        "TLS_ORIGIN_KEY_PEM=a-real-value", loud("X_TOKEN", twin: "ETHEREUM_ANCHOR_PRIVATE_KEY")
      ],
      ".kamal/secrets.canopy" => [
        "X_TOKEN=$X_TOKEN", "X_TOKEN=${CANOPY_X_TOKEN:-CANOPY_X_TOKEN_NOT_SET}",
        loud("ANCHOR_KEY", twin: "CANOPY_ETHEREUM_ANCHOR_PRIVATE_KEY"), loud("X_TOKEN", marker: "A_REAL_VALUE_NOT_SET")
      ]
    }
    aggregate_failures do
      foreign.each do |file, lines|
        lines.each do |line|
          clean, said = scan_secrets(line, file: file)
          expect(clean).to be(false), "#{file}: #{line.inspect} passed"
          expect(said).to include("#{file}: #{line[/\A\w+/]} must be exactly")
        end
      end
    end
  end

  it "demands every canopy remap — without one the overlay inherits the production value" do
    clean, said = scan do |dir|
      path = File.join(dir, ".kamal/secrets.canopy")
      File.write(path, File.readlines(path).grep_v(/\AREDIS_URL=/).join)
    end
    expect(clean).to be(false)
    expect(said).to include(".kamal/secrets.canopy: no REDIS_URL remap")
  end

  it "refuses a secrets file it does not read" do
    clean, said = scan_secrets("X_TOKEN=$X_TOKEN", file: ".kamal/secrets")
    expect(clean).to be(false)
    expect(said).to include(".kamal/secrets: a secrets file this scan does not read")
  end

  # Kamal рендерить маніфест через ERB: така змінна в clear несла б ключ підпису всім ролям під будь-яким іменем.
  it "refuses an ERB tag: Kamal renders the manifest, the scan reads it raw" do
    clean, said = scan_manifest { |cfg| cfg["env"]["clear"]["ANCHOR_SIGNER"] = '<%= ENV["ETHEREUM_ANCHOR_PRIVATE_KEY"] %>' }
    expect(clean).to be(false)
    expect(said).to include("config/deploy.yml: an ERB tag")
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
      [ "export X_TOKEN=$X_TOKEN", "X_TOKEN = ${X_TOKEN}" ].each { |line| expect(scan_secrets(line).first).to be(true), line }
      expect(scan_secrets(loud("X_TOKEN"), file: ".kamal/secrets.canopy").first).to be(true)
    end
  end
end
