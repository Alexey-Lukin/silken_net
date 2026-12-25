# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"
require "yaml"
require_relative "../support/repo_root"

# INF.17 / SEC.22 regression guard. The Ingress Anchor coap daemon (compute.tf systemd
# env-file heredoc) is a SECOND deploy surface for the coap boot contract, outside
# config/deploy.yml. SEC.22 wired the AR-encryption keys into the app deploy surfaces but
# missed this heredoc → the anchor daemon raised SecurityError [SEC.22] on first boot
# (active_record_encryption_keys_check is production-wide, no coap skip). This asserts the
# anchor coap.env carries exactly the coap boot contract:
#   • present: AR-encryption ×3 (production-wide guard), SECRET_KEY_BASE (the image ships no
#     credentials.yml.enc, so the RAILS_MASTER_KEY the template carried until 2026-09-02
#     decrypted nothing and the daemon would have died «Missing secret_key_base» at boot —
#     `active_storage.verifier` calls message_verifier in every Rails process; SEC.22 Phase-2),
#     POSTGRES_PASSWORD + REDIS_URL (DB/enqueue), and the three-line slot
#     switch DEPLOYMENT_SLOT · POSTGRES_DATABASE · REDIS_URL (OPS.37 — one daemon, one slot
#     at a time; a template without all three lines leaves the switch without a home);
#   • absent:  PROVISIONING_MASTER_KEY (master_key_strength_check skips coap_listener) and
#     the signing set (job-only) — a re-added crown-jewel would sit in the anchor's
#     plaintext /proc/environ for nothing.
RSpec.describe "Ingress Anchor coap.env (compute.tf)" do # rubocop:disable RSpec/DescribeClass
  subject(:coap_env_vars) do
    lines  = File.read(REPO_ROOT.join("terraform/compute.tf")).lines
    start  = lines.index { |l| l.include?("<< 'COAP_ENV'") } or raise "coap.env heredoc start not found"
    length = lines[(start + 1)..].index { |l| l.strip == "COAP_ENV" } or raise "coap.env heredoc end not found"
    lines[start + 1, length].filter_map { |l| l[/\A\s*([A-Z][A-Z0-9_]*)=/, 1] }
  end

  it "carries the coap boot-critical set (AR-encryption ×3 + SECRET_KEY_BASE + DB/Redis — SEC.22)" do
    expect(coap_env_vars).to include(
      "SECRET_KEY_BASE", "REDIS_URL", "POSTGRES_PASSWORD",
      "ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY",
      "ACTIVE_RECORD_ENCRYPTION_DETERMINISTIC_KEY",
      "ACTIVE_RECORD_ENCRYPTION_KEY_DERIVATION_SALT"
    )
  end

  # [OPS.37 ⚖️ 2026-09-02] ONE anchor daemon feeds ONE slot at a time (canopy until the first
  # production deploy); the slot is a three-line edit of coap.env + restart, never a second
  # publisher of UDP 5683. A missing line here = a switch with no home, and DEPLOYMENT_SLOT
  # absent falls back to `production` SILENTLY (config/deployment_slot.rb).
  it "carries the three-line intake slot switch (DEPLOYMENT_SLOT · POSTGRES_DATABASE · REDIS_URL — OPS.37)" do
    expect(coap_env_vars).to include("DEPLOYMENT_SLOT", "POSTGRES_DATABASE", "REDIS_URL")
  end

  # [FW.60] The same switch now also carries the OTA handoff: coap READS campaign packages
  # from Solid Cache (DB `<POSTGRES_DATABASE>_cache`, namespace DEPLOYMENT_SLOT) that web/job
  # pack (`Ota::PackageStore` — coap holds no master key, SEC.22). A pair belonging to no
  # single Kamal slot makes every read miss, and only the 24 h OTA watchdog would notice.
  it "pairs DEPLOYMENT_SLOT with that same slot's POSTGRES_DATABASE (FW.60 OTA handoff)" do
    lines  = File.read(REPO_ROOT.join("terraform/compute.tf")).lines
    values = lines.filter_map { |l| l.match(/\A(DEPLOYMENT_SLOT|POSTGRES_DATABASE)=(\S+)\s*\z/)&.captures }.to_h
    kamal  = %w[config/deploy.yml config/deploy.canopy.yml].map do |path|
      clear = YAML.safe_load(File.read(REPO_ROOT.join(path)), aliases: true).dig("env", "clear")
      [ clear["DEPLOYMENT_SLOT"], clear["POSTGRES_DATABASE"] ]
    end

    expect(kamal).to include([ values["DEPLOYMENT_SLOT"], values["POSTGRES_DATABASE"] ])
  end

  it "omits PROVISIONING (coap-guard skips it), the signing set (job-only) and RAILS_MASTER_KEY (Phase-2)" do
    # Denylist = the current job-only signers + PROVISIONING (stable, E.2 key-split) +
    # RAILS_MASTER_KEY (SEC.22 Phase-2, 2026-09-02: decrypts nothing in a container, and a
    # re-added line is the runtime vault dependency the latch dissolves). A NEW
    # ORACLE_*_PRIVATE_KEY added to the signing set must be added here too (a derive-from-SDL form
    # would auto-cover it — kept explicit: the set moves by deliberate change — W5 took two members, W2 one, SEC.17 activation would take one more). The W2 slasher and the W1 minter stay listed: both left the signing set, but their keys hold SLASHER_ROLE/MINTER_ROLE on the testnet SCC, where the roles stand (no revocation planned — Р3, 2026-12-20; DOC-T.131).
    forbidden = %w[
      PROVISIONING_MASTER_KEY ORACLE_MINTER_PRIVATE_KEY
      ETHEREUM_ANCHOR_PRIVATE_KEY
      ORACLE_SLASHER_PRIVATE_KEY
      RAILS_MASTER_KEY
    ]
    expect(coap_env_vars & forbidden).to be_empty
  end

  # [INF.21] Тег, якого в реєстрі немає, мовчить аж до `docker pull` на анкері, тобто після apply і reset. Тож валідація
  # пускає лише форму, яку дзеркало ставить на кожен образ, і сентинел дефолту.
  # 🔒 Стеля: судить регекс, а не реєстр — образ саме з цим sha міг і не збиратись.
  it "refuses at plan time any image tag but the one the mirror puts on every build" do
    variable = code_only("terraform/variables.tf")[/^variable "coap_daemon_image" \{.*?^\}/m]
    pattern  = variable[/can\(regex\("([^"]+)"/, 1].to_s
    accepted = %w[sha-6677616 PIN_ME v0.12.0 0.12.0 latest sha-main].select { |tag| "ghcr.io/alexey-lukin/silken_net:#{tag}".match?(pattern) }

    expect(accepted).to eq(%w[sha-6677616 PIN_ME])
    expect(REPO_ROOT.join(".github/workflows/mirror-ghcr.yml").read).to match(/^ +type=sha,prefix=sha-$/)
  end

  # [INF.17] Кінця потоку UDP не має, тож без `-T` socat лишає по процесу на кожну пару адреса:порт, яку будь-коли бачив.
  # Строк стоїть між двома межами. Знизу — розмова самої Королеви: коротший обривав би відповідь, на яку вона ще чекає.
  # Згори — процеси юніта: systemd дає йому 15 % від threads-max, на 2 ГБ анкера ≈ 2300, і на цій межі виходить сам слухач,
  # а одна чужа адреса під hashlimit набирає сплеск + темп × строк.
  it "frees the relay's process after the Queen's conversation and before one address can exhaust the unit" do
    script = code_only("terraform/compute.tf")
    idle   = script[/^ExecStart=.*socat -T (\d+) UDP4-LISTEN:/, 1].to_i
    budget = REPO_ROOT.join("firmware/queen/sim7070_coap.h").read[/#define COAP_CONV_BUDGET_MS\s+(\d+)u/, 1]
    # Кожна команда, що ВПУСКАЄ на порт, а не перша згадка ліміту: першою стоїть перевірка `-C`, і вона нічого не впускає.
    accepts = script.gsub(/\\\n\s*/, "").split(/\|\||\n/).grep(/iptables -[AI] INPUT .*--dport 5683\b.*-j ACCEPT/)
    limits  = accepts.map { it.match(/--hashlimit-upto (\d+)\/sec --hashlimit-burst (\d+) --hashlimit-mode srcip/)&.captures&.map(&:to_i) }

    expect(idle).to be > Integer(budget) / 1000
    expect(limits).to be_any
    expect(limits).to all(satisfy("тримати 15 % від threads-max") { |limit| limit && limit[1] + limit[0] * idle < 2300 })
  end

  # [INF.17] На кожну сміттєву датаграму демон друкує рядок, а порт відкритий світові: журнал без стелі заповнює диск.
  it "bounds the daemon's log on disk" do
    run = REPO_ROOT.join("terraform/compute.tf").read[/^ExecStart=\/usr\/bin\/docker run .*?coap_listener$/m]

    expect(run).to match(/--log-opt max-size=\d+m\b/).and match(/--log-opt max-file=\d\b/)
  end

  # [INF.17] Хто бере UDP 5683 після перезавантаження анкера. Біжить сам блок вибору зі стартового скрипта — він виконується
  # на КОЖНОМУ завантаженні. Підставні systemctl і docker: справжні є лише на анкері.
  # 🔒 Стеля: рішення скрипта, а не поведінка systemd, docker чи socat.
  describe "the intake after a reset [INF.17]" do
    # systemctl у мініатюрі: enabled — що підніметься на завантаженні саме, active — що живе зараз.
    let(:systemctl) do
      <<~'SH'
        #!/bin/sh
        verb=$1; shift; now=
        for word in "$@"; do case $word in --now) now=1 ;; -*) ;; *) unit=$word ;; esac; done
        case $verb in
          enable)        touch "$ANCHOR/enabled/$unit"; [ -z "$now" ] || touch "$ANCHOR/active/$unit" ;;
          disable)       rm -f "$ANCHOR/enabled/$unit"; [ -z "$now" ] || rm -f "$ANCHOR/active/$unit" ;;
          start|restart) touch "$ANCHOR/active/$unit"; [ "$unit" != coap-daemon ] || echo "$PIN" > "$ANCHOR/container" ;;
          stop)          rm -f "$ANCHOR/active/$unit" ;;
          is-enabled)    [ -e "$ANCHOR/enabled/$unit" ] ;;
          is-active)     [ -e "$ANCHOR/active/$unit" ] ;;
        esac
      SH
    end
    # docker, у якому є лише образи з файлу: стягнути нового він не може, а образ, на якому стоїть контейнер демона, `rmi` без
    # `-f` не віддає — так робить і справжній (прогнано на 20.10.24 із Debian 12).
    let(:docker) do
      <<~'SH'
        #!/bin/sh
        for last in "$@"; do :; done
        case $1 in
          image)  grep -qxF "$last" "$ANCHOR/images" ;;
          images) grep "^$last:" "$ANCHOR/images" ;;
          rmi)    shift; refused=0
                  for image in "$@"; do
                    if grep -qxF "$image" "$ANCHOR/container"; then refused=1; continue; fi
                    grep -vxF "$image" "$ANCHOR/images" > "$ANCHOR/left"; mv "$ANCHOR/left" "$ANCHOR/images"
                  done
                  exit $refused ;;
        esac
      SH
    end
    let(:pin) { "ghcr.io/alexey-lukin/silken_net:sha-0000002" }
    let(:startup_script) do
      REPO_ROOT.join("terraform/compute.tf").read[/^ *# Bring-up priority:.*?(?=^ *logger -t ingress-anchor "Anchor configured)/m]
               .gsub("${var.coap_daemon_image}", pin)
               .gsub('${split(":", var.coap_daemon_image)[0]}', pin.split(":").first)
               .gsub("/etc/silkennet", "$ANCHOR")
    end

    # Анкер на час прикладу; блок дістає `shell`, а `reset` — це «піднялось увімкнене, тоді побіг стартовий скрипт».
    def on_an_anchor(enabled:, coap_env:, images: [ pin ], container: nil)
      Dir.mktmpdir do |dir|
        FileUtils.mkdir_p(%w[bin enabled active].map { |name| "#{dir}/#{name}" })
        { "systemctl" => systemctl, "docker" => docker, "logger" => "#!/bin/sh\n" }
          .each { |name, body| File.write("#{dir}/bin/#{name}", body, perm: 0o755) }
        File.write("#{dir}/coap.env", coap_env)
        File.write("#{dir}/images", images.join("\n"))
        File.write("#{dir}/container", "#{container}\n")
        FileUtils.touch(enabled.map { |unit| "#{dir}/enabled/#{unit}" })

        env = { "ANCHOR" => dir, "PIN" => pin, "PATH" => "#{dir}/bin:#{ENV.fetch("PATH")}", "APP_HOST_IP" => "10.0.0.3" }
        yield dir, ->(shell) { system(env, "bash", "-ec", shell, exception: true) }
      end
    end

    def intake_after_reset(dir, shell)
      FileUtils.rm_rf(Dir["#{dir}/active/*"])
      FileUtils.cp(Dir["#{dir}/enabled/*"], "#{dir}/active")
      shell.call(startup_script)
      Dir.children("#{dir}/active")
    end

    # Рецепт береться звідти, де його прочитає оператор: перемикання, яке скрипт скасує на першому ж reset, гірше за
    # жодного — людина вважає, що стоїть на запасному шляху.
    %w[terraform/compute.tf docs/06_08_Resilience_and_Failover_Policy.md].each do |home|
      it "stays with the relay the operator switched to by the recipe in #{home}" do
        recipe = REPO_ROOT.join(home).read[/systemctl [\w -]*coap-daemon && systemctl [\w -]*coap-relay/]

        on_an_anchor(enabled: %w[coap-daemon], coap_env: "REDIS_URL=redis://filled\n") do |dir, shell|
          shell.call(recipe)
          expect(intake_after_reset(dir, shell)).to eq(%w[coap-relay])
        end
      end
    end

    # Другий бік того самого рішення: релей, піднятий самим скриптом, поки coap.env порожній, словом оператора не є —
    # інакше заповнений анкер ніколи не перейшов би на демон.
    it "leaves the relay it brought up by itself once coap.env is filled" do
      on_an_anchor(enabled: [], coap_env: "REDIS_URL=REQUIRED_SECRET_NOT_SET\n") do |dir, shell|
        expect(intake_after_reset(dir, shell)).to eq(%w[coap-relay])

        File.write("#{dir}/coap.env", "REDIS_URL=redis://filled\n")
        expect(intake_after_reset(dir, shell)).to eq(%w[coap-daemon])
      end
    end

    # Диск анкера 20 ГБ, образ — понад гігабайт, і прибирати попередні піни більше нема кому. Останній із них живе ще одне
    # завантаження: чи піднявся демон на новому, скрипт не знає, а відкат не мусить чекати на реєстр.
    it "drops the images of earlier pins, the last of them only a boot later, and nothing else" do
      oldest, last = %w[0000000 0000001].map { |sha| pin.sub("0000002", sha) }
      others = [ pin, "busybox:1.37" ]
      on_an_anchor(enabled: %w[coap-daemon], coap_env: "REDIS_URL=redis://filled\n", images: [ oldest, last, *others ], container: last) do |dir, shell|
        intake_after_reset(dir, shell)
        expect(File.readlines("#{dir}/images", chomp: true)).to eq([ last, *others ])

        intake_after_reset(dir, shell)
        expect(File.readlines("#{dir}/images", chomp: true)).to eq(others)
      end
    end

    # Хибний пін: демон минулого піна systemd підняв ще до скрипта, а де його ніколи не було — порт бере релей.
    it "keeps somebody on the port on the first boot under a pin whose image is absent" do
      on_an_anchor(enabled: %w[coap-daemon], coap_env: "REDIS_URL=redis://filled\n", images: []) do |dir, shell|
        expect(intake_after_reset(dir, shell)).to eq(%w[coap-daemon])
      end
      on_an_anchor(enabled: [], coap_env: "REDIS_URL=redis://filled\n", images: []) do |dir, shell|
        expect(intake_after_reset(dir, shell)).to eq(%w[coap-relay])
      end
    end

    # Друге таке завантаження поспіль: юніт на диску вже несе новий пін, демон увімкнений, але не живий, і systemd пробує
    # його далі. Релей на тому порту не дав би йому стати, коли образ зʼявиться, — аж до наступного reset.
    it "keeps the relay off the port of a daemon systemd is still retrying" do
      on_an_anchor(enabled: %w[coap-daemon], coap_env: "REDIS_URL=redis://filled\n", images: []) do |dir, shell|
        shell.call(startup_script)
        expect(Dir.children("#{dir}/active")).to be_empty
      end
    end
  end
end
