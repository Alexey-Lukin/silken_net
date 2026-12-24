# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "spec_helper"
require "kamal"
require "tmpdir"
require_relative "../support/repo_root"

# [INF.4] `config/deploy.yml` is the one deploy artefact NOTHING validated. YAML-parsing it
# proves only that it is well-formed text; whether KAMAL accepts it is a different question,
# and the answer was NO for an unknown length of time.
#
# 🔴 THE DEFECT THIS EXISTS FOR, measured 2026-08-31: the manifest carried
# `boot: { proxy: { publish: [...] } }`, and `Kamal::Configuration::Boot` accepts exactly
# `limit` · `wait` · `parallel_roles`. So EVERY kamal invocation died with
# `ERROR (Kamal::ConfigurationError): boot: unknown key: proxy` — i.e. `kamal deploy` on
# deploy day would not have reached SSH, let alone the registry. Reproduced against the
# previous commit, so it was shipped, not introduced. ⊕ It was also redundant even in a
# legal form: proxy ports are CLI options of `kamal proxy boot` whose defaults are the
# very 80/443 the block set.
#
# 🔑 Why nothing caught it: every existing deploy gate reads the manifest as TEXT
# (`deploy_secret_scan` greps, `env_fetch_declaration_spec` parses YAML) and none of them
# asks the TOOL. A config can be valid YAML, pass every regex, mirror every secret — and
# still be rejected by the only consumer that matters.
#
# 💰 Perimeter priced BEFORE switching on (00_08 §5): `kamal config` needs NO secrets — they
# resolve lazily, so a bare run exits 0 with an empty environment — and costs ~0.5 s per
# destination. Zero setup, ~1 s total.
#
# 🔒 DECLARED CEILING: this judges the config's SHAPE, never its VALUES. A perfectly valid
# manifest pointing at the wrong host, the wrong image or an unreachable server passes here.
# Declared at file scope (not inside the example group) so the examples can be generated from
# it without tripping RSpec/LeakyConstantDeclaration; prefixed to stay collision-free across specs.
KAMAL_DESTINATIONS = { "production" => nil, "canopy" => "canopy" }.freeze

RSpec.describe "config/deploy.yml is accepted by Kamal itself" do # rubocop:disable RSpec/DescribeClass
  def config_for(destination)
    Kamal::Configuration.create_from(
      config_file: REPO_ROOT.join("config/deploy.yml"),
      destination: destination
    )
  end

  KAMAL_DESTINATIONS.each do |slot, destination|
    it "loads without a ConfigurationError for #{slot}" do
      expect { config_for(destination) }.not_to raise_error
    end
  end

  # [OPS.22] These examples judge with the kamal of Gemfile.lock, so a deploy must run that one: 2.13 refused
  # our canopy accessory port while 2.12 took it. Until 2026-12-24 both workflows ran `gem install kamal -v
  # '~> 2.13.0'` — any newer patch and the newest of every dependency, past the lock and its release-age
  # quarantine, in the job that holds every deploy secret.
  # 🔒 Ceiling: judges the step as written; that it yields the lock's 25 gems was measured once, locally.
  describe "a deploy runs the kamal these examples judge with [OPS.22]" do
    %w[deploy.yml deploy-production.yml].each do |workflow|
      it "takes it from Gemfile.lock, with no secret in the installing step, in #{workflow}" do
        steps   = YAML.safe_load(REPO_ROOT.join(".github/workflows", workflow).read, aliases: true).dig("jobs", "deploy", "steps")
        install = steps.find { |step| step["name"] == "Install Kamal" }
        ruby    = steps.find { |step| step["uses"].to_s.start_with?("ruby/setup-ruby@") }

        aggregate_failures do
          # Line for line: an `include` let through a secret inlined in `run:`, and an install before its settings.
          expect(install).to eq("name" => "Install Kamal", "run" => <<~'SH')
            bundle config set --local only deploy
            bundle config set --local frozen true
            bundle install
            echo "$GITHUB_WORKSPACE/bin" >> "$GITHUB_PATH"
          SH
          expect(ruby["with"].to_h).not_to include("ruby-version")
          expect(steps.filter_map { |step| step["run"] }.grep(/\bgem install\b/)).to be_empty
        end
      end
    end

    # An empty or misspelt group installs nothing and still exits 0; a second gem in it is one more passenger.
    it "keeps kamal alone in the group that step installs" do
      expect(Bundler.definition.dependencies_for([ :deploy ]).map(&:name)).to eq([ "kamal" ])
    end
  end

  # 🔴 `${VAR}` inside env.clear is NOT interpolated by Kamal — it is emitted verbatim as
  # `--env VAR="${VAR}"` in the `docker run` Kamal executes OVER SSH, so the REMOTE shell
  # expands it against the host's environment, where the variable is unset → "". Measured on
  # live canopy 2026-09-02 (`RELEASE_VERSION` arrived empty; Sentry discarded the release on
  # every event while manifest, workflows and canon all said "set by CI"). The manifest is
  # ERB-rendered (`<%= ENV[...] %>`) if a value must come from the deploying shell; a bash
  # form here is a promise the container never receives.
  describe "env.clear never carries a shell interpolation [S2.4]" do
    KAMAL_DESTINATIONS.each do |slot, destination|
      it "has no ${...} in any env.clear value on #{slot}" do
        config = config_for(destination)
        # [OPS.37] A hostless role (canopy's neutralised `coap`, `allow_empty_roles: true`) has no
        # primary host and no container — nothing to inject into, nothing to judge.
        roles  = config.roles.select { |r| r.hosts.any? }.to_h { |r| [ r.name, r.env(r.primary_host).clear ] }
        roles["<global>"] = config.env.clear
        offenders = roles.flat_map { |role, env| env.filter_map { |k, v| "#{role}:#{k}=#{v}" if v.to_s.include?("${") } }

        expect(offenders).to be_empty
      end
    end
  end

  describe "the origin-TLS contract [INF.4]" do
    # Both slots must present a certificate: Cloudflare is Full (strict) on both zones, and an
    # origin with no cert answers 521/525 on every request — a silent-origin failure, not a
    # boot crash, so nothing else would report it.
    KAMAL_DESTINATIONS.each do |slot, destination|
      it "carries a CUSTOM certificate (not ACME) on #{slot}" do
        proxy = config_for(destination).proxy
        expect(proxy.custom_ssl_certificate?).to be(true),
                                                 "#{slot}: proxy.ssl is not a custom cert pair — " \
                                                 "Origin CA is the ratified one, not ACME (INF.4, 06_01 §Сертифікат НА ORIGIN)"
      end
    end

    # 🔴 The trap this pins is FRESH: the base `proxy:` block went live 2026-08-31, and
    # destination config DEEP-MERGES for hashes — so a canopy with no `proxy.host` of its own
    # silently inherits the PRODUCTION hostname and routes staging traffic on it.
    it "routes each slot on its OWN host" do
      hosts = KAMAL_DESTINATIONS.transform_values { |d| config_for(d).raw_config.dig("proxy", "host") }
      expect(hosts.values).to all(be_a(String))
      expect(hosts.values.uniq.size).to eq(2), "both slots route on the same host: #{hosts.inspect}"
      expect(hosts.fetch("canopy")).to start_with("canopy.")
    end
  end

  # 🔴 [INF.4] A TLS-terminating kamal-proxy DROPS the incoming X-Forwarded-For unless told otherwise
  # (`--forward-headers` defaults to `!tls`), and the anchor's HAProxy is `mode tcp` — so the app saw the
  # anchor's private address for EVERY visitor. Measured 2026-12-24 through the pinned proxy (v0.10.5) with
  # Thruster and this app behind it: a public `/metrics` answered 200, fail2ban never fired (the private
  # safelist wins first), and five wrong logins from one visitor gave the next one a 429.
  describe "the visitor's address reaches the app [INF.4]" do
    KAMAL_DESTINATIONS.each do |slot, destination|
      it "makes the TLS-terminating proxy forward X-Forwarded-For on #{slot}" do
        expect(config_for(destination).role("web").proxy.deploy_options).to include("forward-headers": true)
      end
    end
  end

  # 🔴 [DEPLOY-1] Дефолт Kamal — 30 с, а entrypoint до старту Puma ганяє `db:prepare`. Не вклався — kamal-proxy
  # вбиває web, і job із coap не стартують (`Cli::App::Boot`). Межа — найдовший виміряний бут, 4.5 хв
  # (`06_06 §6`, drill #2). 🔒 Стеля: судить строк, а не бут; холодного підйому production ще не було.
  describe "the proxy outwaits the longest boot measured [DEPLOY-1]" do
    KAMAL_DESTINATIONS.each do |slot, destination|
      it "gives the new web container more than 4.5 minutes on #{slot}" do
        expect(config_for(destination).role("web").proxy.deploy_options[:"deploy-timeout"].to_i).to be > 270
      end
    end
  end

  # [OPS.37 review 2026-09-02] `-c N` on the job `cmd:` and `DB_POOL` in its env are ONE
  # decision — the pool must exceed Sidekiq concurrency (06_05) — and it lived in a comment:
  # drop canopy's `cmd:` override and deep_merge inherits the base command, i.e. concurrency
  # 15 (config/sidekiq.yml) against `DB_POOL: 6` → ConnectionTimeoutError on every job, on a
  # slot nothing scrapes. Resolved through Kamal so the INHERITED value is what gets judged.
  describe "the Sidekiq concurrency ⟷ DB_POOL pair on the job role [OPS.37]" do
    KAMAL_DESTINATIONS.each do |slot, destination|
      it "keeps DB_POOL above Sidekiq concurrency on #{slot}" do
        job  = config_for(destination).role("job")
        conc = job.cmd.to_s[/\s-c\s+(\d+)/, 1]&.to_i ||
               YAML.safe_load_file(REPO_ROOT.join("config/sidekiq.yml"), permitted_classes: [ Symbol ]).fetch(:concurrency)
        pool = job.env(job.primary_host).clear.fetch("DB_POOL").to_i
        expect(pool).to be > conc, "#{slot}: DB_POOL=#{pool} does not exceed Sidekiq concurrency #{conc} — pool starvation"
      end
    end
  end

  # 🔴 [INF.17] A host port is EXCLUSIVE, and Kamal starts a role's new container BEFORE it stops the old
  # one (`Cli::App::Boot#run`), so a role that publishes a port dies on every run after the first: «port is
  # already allocated» (measured 2026-12-24 with two containers) — and the roles queued behind it never
  # boot. `coap` stood that way in front of `job`, invisible on canopy, where the role has no hosts.
  # The hook is RUN here by Kamal's own `run_hook`, the way `app boot` runs it, against a `kamal` that
  # only records its call — so the variables it reads are the gem's, and a bump that renames one reds.
  # 🔒 Ceiling: this proves WHO gets stopped, not that the stop succeeds: Kamal swallows a failed `docker stop`.
  describe "a role that publishes a host port is stopped before its successor starts [INF.17]" do
    def roles_stopped_by_the_hook(destination, only: nil)
      cli_class = Kamal::Cli::App # loads the gem's KAMAL first, so the stub below is what stays
      stub_const("KAMAL", Kamal::Commander.new)
      KAMAL.configure(config_file: REPO_ROOT.join("config/deploy.yml"), destination: destination)
      KAMAL.verbosity = :error
      KAMAL.holding_lock = true
      KAMAL.specific_roles = only
      cli = cli_class.new
      allow(cli).to receive_messages(command: "app", subcommand: "boot")

      path = ENV.fetch("PATH")
      Dir.mktmpdir do |bin|
        File.write("#{bin}/kamal", %(#!/bin/sh\necho "lock=$KAMAL_LOCK $*" > "#{bin}/call"\n), perm: 0o755)
        ENV["PATH"] = "#{bin}:#{path}"
        cli.send(:run_hook, "pre-app-boot", hosts: KAMAL.app_hosts.join(","))
        call = File.exist?("#{bin}/call") ? File.read("#{bin}/call") : ""
        call[/\Alock=true app stop .*--roles (\S+)/, 1].to_s.split(",")
      end
    ensure
      ENV["PATH"] = path if path
    end

    KAMAL_DESTINATIONS.each do |slot, destination|
      it "stops exactly the port holders on #{slot}" do
        holders = config_for(destination).roles.select { |r| r.hosts.any? && r.option_args.include?("--publish") }

        expect(roles_stopped_by_the_hook(destination)).to eq(holders.map(&:name))
      end
    end

    # `kamal deploy --roles web` boots no coap, so stopping it there would leave it down for good.
    it "leaves a role alone when the run does not boot it" do
      expect(roles_stopped_by_the_hook(nil, only: %w[web job])).to be_empty
    end
  end

  # 🔴 [OPS.37 · 06_01 Фаза 5] Both slots share one machine until production's first render, then production
  # gets its own (⚖️ 2026-09-03). The anchor stays the only public address and its HAProxy sends all of 443
  # to ONE backend, so the slot it does not point at goes dark behind a green `kamal deploy`, whose
  # healthcheck is internal. Green while the manifests name one machine, RED the moment they name two:
  # the cure is the route and the agents (Фаза 5), not these examples.
  # 🔒 Ceiling: the heredoc as written — not the live HAProxy, not the metadata it fills in, and not :80.
  describe "two slots on two machines [OPS.37]" do
    let(:configs) { KAMAL_DESTINATIONS.transform_values { |destination| config_for(destination) } }

    # Where HAProxy sends a TLS connection for `name`: comments do not count, an SNI rule acts only behind
    # BOTH tcp-request lines, everything else is the default backend. Each way to get it wrong was run on
    # HAProxy 2.6 (2026-12-24): the config loads as valid, and canopy lands on production.
    def anchor_target_for(name)
      heredoc  = REPO_ROOT.join("terraform/compute.tf").read[/<< HAPROXY_CFG\n(.*?)\nHAPROXY_CFG$/m, 1]
      sections = heredoc.gsub(/#.*$/, "").split(/^(?=(?:frontend|backend) )/)
      tls      = sections.find { |section| section.match?(/^\s*bind \*:443\b/) }
      waits    = [ /^\s*tcp-request inspect-delay \d/, /^\s*tcp-request content accept if \{ req\.ssl_hello_type 1 \}/ ]
      by_name  = tls[/^\s*use_backend (\S+) if \{ req\.ssl_sni -i #{Regexp.escape(name)} \}/, 1] if waits.all? { |line| tls.match?(line) }
      backend  = by_name || tls[/^\s*default_backend (\S+)/, 1]

      sections.find { |section| section.start_with?("backend #{backend}\n") }[/^\s*server \S+ (\S+):443\b/, 1]
    end

    it "sends each slot's name to its own machine" do
      machines = configs.values.flat_map { |config| config.role("web").hosts }.uniq
      targets  = configs.values.map { |config| anchor_target_for(config.raw_config.dig("proxy", "host")) }

      expect(targets).to all(match(/\A\S+\z/))
      expect(targets.uniq.size).to be >= machines.size,
                                   "#{machines.inspect} serve the web, the anchor sends every name to #{targets.uniq.inspect} (06_01 Фаза 5, step 3; " \
                                   "only the spelling given there is read — another valid HAProxy form counts as the default backend)"
    end

    # An accessory the canopy manifest does not override is inherited together with its HOST, and Kamal
    # takes the deploy lock on every host a manifest names (`Cli::Base#ensure_run_directory`): a canopy
    # deploy would log in to production's machine, and fail whenever that one is down.
    it "keeps each manifest on one machine, with an Alloy there" do
      expect(configs.transform_values { |config| config.all_hosts.size }).to eq("production" => 1, "canopy" => 1)
      expect(configs.values.map { |config| config.accessories.map(&:name) }).to all(include("alloy"))
    end
  end

  # ⚠️ Size pin: every example above is vacuous if the destination map is emptied or renamed,
  # and "no error raised" is the shape that goes green loudest on an empty set.
  it "judges both destinations, and both manifests exist" do
    expect(KAMAL_DESTINATIONS.size).to eq(2)
    expect(REPO_ROOT.join("config/deploy.yml")).to exist
    expect(REPO_ROOT.join("config/deploy.canopy.yml")).to exist
  end
end
