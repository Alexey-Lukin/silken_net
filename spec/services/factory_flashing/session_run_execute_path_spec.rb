# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [SEC.3] EXECUTE-шлях із fake STM32_Programmer_CLI — інтеграція без заліза.
#
# Unit-спеки Executor мокають Open3; тут навпаки — РЕАЛЬНИЙ fork/exec у
# шим-бінарник на PATH. Доводимо ОРКЕСТРАЦІЮ: повну Session (HKDF row →
# CommandBuilder → subprocess → AuditTrail transcript → AASM), capture
# stdout/stderr/exit, stop-on-fail порядок. Семантики CLI шим не судить — він
# приймає будь-які аргументи (так прожив транскрипт без `-c` у кожному рядку);
# форму виклику звірено з мануалом ST, решта — bench (00_07 SEC.3).
#
# Сценарії шима керуються ENV: FAKE_STM32_MODE = ok | verify_fail | rdp_fail | erase_fail | no_probe;
# FAKE_STM32_KEY_PAGE — перше слово стор. 124 у preflight (дефолт FFFFFFFF = чиста);
# FAKE_STM32_NAME_PAGE — рядки стор. 127, коли про неї питають (дефолт — стерта).
RSpec.describe FactoryFlashing::Session, ".run", type: :service do
  let(:operator)   { create(:user, :super_admin) }
  let(:supervisor) { create(:user, :admin, organization: operator.organization) }
  let(:tree)       { create(:tree) }
  let(:master_key_source) do
    instance_double(FactoryFlashing::MasterKeySource::EnvAdapter).tap do |dbl|
      allow(dbl).to receive(:fetch_master_key).and_return("master")
    end
  end

  def make_session(**overrides)
    create(:provisioning_session,
           operator: operator, supervisor: supervisor,
           device_uid: tree.did, state: "supervisor_approved",
           supervisor_approved_at: Time.current,
           gilka: "A",
           **overrides)
  end

  # Шим пише кожен arg-vector у лог-файл — тести звіряють порядок і обрив.
  def shim_script
    <<~SH
      #!/bin/sh
      echo "$@" >> "$FAKE_STM32_LOG"
      case "$@" in
        *"-r32 0x1FFF7590"*) echo "0x1FFF7590 : 0039002F 31385115 38323634"
                             echo "0x0803E000 : ${FAKE_STM32_KEY_PAGE:-FFFFFFFF}";;
      esac
      case "$@" in
        *"-r32 0x0803F800"*) echo "${FAKE_STM32_NAME_PAGE:-0x0803F800 : FFFFFFFF FFFFFFFF FFFFFFFF FFFFFFFF}";;
      esac
      case "$FAKE_STM32_MODE" in
        verify_fail)
          case "$@" in
            *"-w32 0x0803E000"*) echo "Error: Data mismatch found at 0x0803E004" >&2; exit 7;;
          esac;;
        rdp_fail)
          case "$@" in
            *"-ob RDP="*) echo "Error: Target lost connection during option-bytes" >&2; exit 21;;
          esac;;
        no_probe) echo "Error: No debug probe detected with SN" >&2; exit 1;;
        erase_fail)
          case "$@" in
            *" -e "*) echo "Error: Target lost connection during erase" >&2; exit 5;;
          esac;;
      esac
      echo "FAKE-CLI OK: $1 $2"
      exit 0
    SH
  end

  around do |example|
    Dir.mktmpdir("fake-stm32-") do |dir|
      exe = File.join(dir, "STM32_Programmer_CLI")
      File.write(exe, shim_script)
      File.chmod(0o755, exe)

      orig_path = ENV["PATH"]
      orig_mode = ENV["FAKE_STM32_MODE"]
      orig_log  = ENV["FAKE_STM32_LOG"]
      orig_page = ENV["FAKE_STM32_KEY_PAGE"]
      orig_name = ENV["FAKE_STM32_NAME_PAGE"]
      begin
        ENV["PATH"] = "#{dir}#{File::PATH_SEPARATOR}#{orig_path}"
        ENV["FAKE_STM32_LOG"] = File.join(dir, "invocations.log")
        ENV["FAKE_STM32_MODE"] = "ok"
        ENV.delete("FAKE_STM32_KEY_PAGE")
        ENV.delete("FAKE_STM32_NAME_PAGE")
        example.run
      ensure
        ENV["PATH"] = orig_path
        ENV["FAKE_STM32_MODE"] = orig_mode
        ENV["FAKE_STM32_LOG"] = orig_log
        ENV["FAKE_STM32_KEY_PAGE"] = orig_page
        ENV["FAKE_STM32_NAME_PAGE"] = orig_name
      end
    end
  end

  def shim_invocations
    path = ENV.fetch("FAKE_STM32_LOG")
    File.exist?(path) ? File.readlines(path, chomp: true) : []
  end

  describe "happy path (FAKE_STM32_MODE=ok)" do
    it "runs the full Session through real subprocesses and lands :completed" do
      session = make_session
      outcome = described_class.run(
        session: session,
        executor: FactoryFlashing::Executor.new(dry_run: false, io: StringIO.new),
        master_key_source: master_key_source
      )

      expect(session.reload).to be_completed

      # Кожна команда реально виконалась і захоплена з живим stdout/exit 0
      expect(outcome.transcript).to all(have_attributes(status: 0))
      expect(outcome.transcript.map(&:stdout)).to all(include("FAKE-CLI OK"))

      # Кожен виклик під'єднується сам: UID-read → стирання → запис → IWDG-заморозка → RDP
      log = shim_invocations
      expect(log.size).to eq(outcome.transcript.size)
      expect(log).to all(start_with("-c port=SWD mode=UR "))
      expect(log.first).to include("-r32 0x1FFF7590")
      expect(log).to include(a_string_matching(/-w32 0x0803E000 0x4B45594C /)) # KEYL magic
      expect(log.last).to include("-ob RDP=")

      expect(outcome.audit_log).to be_persisted
      # монтаж записано, а «залізо підтвердило» скаже лише пульс вузла (UI.7)
      expect(MaintenanceRecord.find_by!(maintainable: tree))
        .to have_attributes(action_type: "installation", hardware_verified: false)
    end

    # Свідок майстра лишається на сесії, і лише там: у журнал, звідки рядка не прибрати, він не йде.
    it "leaves the check value of the station's master on the session and nowhere else" do
      session = make_session
      live_service(session).run

      check = session.reload.master_key_check
      expect(check).to eq(HardwareKeyService.derive_master_check(master_key: "master"))
      expect([ AuditLog, MaintenanceRecord ].flat_map { |journal| journal.all.map(&:attributes) }.to_json).not_to include(check)
    end
  end

  def live_service(session, source: master_key_source, **opts)
    described_class.new(session: session, device: nil, master_key_source: source,
                        executor: FactoryFlashing::Executor.new(dry_run: false, io: StringIO.new), **opts)
  end

  # [SEC.3] Одна плата — один прогін. Замок консультативний, тож поза транзакцією фікстури: друге
  # з'єднання тут справжнє — рівно той процес, що шиє цю плату в іншому вікні.
  describe "замок плати" do
    let(:session) { make_session }
    let(:key)     { described_class.device_lock_key(session.device_uid) }
    let(:other)   { PG.connect(**ActiveRecord::Base.connection.raw_connection.conninfo_hash.compact) }

    after { other.close }

    def free_for_others?
      free = other.exec("SELECT pg_try_advisory_lock(#{key})").getvalue(0, 0) == "t"
      other.exec("SELECT pg_advisory_unlock(#{key})") if free
      free
    end

    it "поки плату шиє інший прогін — відмова до дотику, і схвалення ціле" do
      other.exec("SELECT pg_advisory_lock(#{key})")

      expect { live_service(session).run }.to raise_error(described_class::PreflightError, /зараз шиє інший прогін/)
      expect(shim_invocations).to be_empty
      expect(session.reload).to be_supervisor_approved

      other.exec("SELECT pg_advisory_unlock(#{key})")
      expect(live_service(session).run.session).to be_completed
    end

    # Найгірша мить — між відкатом і записом ключа чипа: хто влізе туди, прочитає стару епоху.
    it "тримається крізь відкат і запис провалу, а тоді знімається" do
      ENV["FAKE_STM32_MODE"] = "rdp_fail"
      service = live_service(session)
      free_while_failing = nil
      allow(service).to receive(:capture_failure).and_wrap_original do |original, error|
        free_while_failing = free_for_others?
        original.call(error)
      end

      expect { service.run }.to raise_error(FactoryFlashing::Executor::CommandFailedError)
      expect(free_while_failing).to be(false)
      expect(free_for_others?).to be(true)
    end

    # Прозорий reconnect, поки CLI читав плату: далі прогін ішов би іншою сесією бази, без замка, і мовчки.
    it "зник до заявки — прогін стає, плати не стерто, схвалення ціле" do
      service = live_service(session)
      allow(service).to receive(:read_board!).and_wrap_original do |original|
        original.call
        ActiveRecord::Base.connection.execute("SELECT pg_advisory_unlock(#{key})")
      end

      expect { service.run }.to raise_error(SessionAdvisoryLock::Lost)
      expect(shim_invocations.grep(/ -e | -w32 /)).to be_empty
      expect(session.reload).to be_supervisor_approved
    end

    it "знімається й після успішного прогону" do
      live_service(session).run

      expect(free_for_others?).to be(true)
    end
  end

  # [FW.17] `active` без живого процесу: прогін забрав схвалення, міг записати KEYL і зник (SIGKILL,
  # живлення хоста). Епоху за нього платить наступна сесія тієї самої плати.
  describe "обірваний прогін" do
    let!(:dead) { make_session(state: "active", started_at: 1.hour.ago) }

    it "продовжити не можна — вихід названо, плати не торкнуто" do
      expect { live_service(dead).run }
        .to raise_error(described_class::PreflightError, /got active\) — переконайся, що її прогін не живий; далі нова сесія/)
      expect(shim_invocations).to be_empty
    end

    it "перший провіжн: наступна сесія закриває його й не шиє його ключа" do
      fresh = make_session
      live_service(fresh).run

      expect(dead.reload).to have_attributes(state: "failed", error_message: /закрито сесією ##{fresh.id}/)
      flashed = flash_image(shim_invocations)[0x0803E004]
      expect(flashed).not_to eq("0x#{HardwareKeyService.derive_lora_key(tree.did, epoch: 0, master_key: 'master')[0, 8]}")
      expect(HardwareKey.find_by!(device_uid: tree.did).epoch).to eq(1)
    end

    it "re-provision: епоха обірваного прогону вважається спаленою" do
      HardwareKeyService.provision(tree, master_key: "master")
      live_service(make_session).run

      key = HardwareKey.find_by!(device_uid: tree.did)
      expect(key.epoch).to eq(2)
      expect(flash_image(shim_invocations)[0x0803E004]).to eq("0x#{key.aes_key_hex[0, 8]}")
    end

    # Під RDP L1 (так шиє дефолт) чип на читання Flash відповідає помилкою, тож наступна сесія до стирання не доходить.
    # Епоху обірваного прогону вона мусить сплатити й тоді: інакше ключа, з яким чип живе, у базі немає.
    it "закривається й тоді, коли плати не прочитати" do
      HardwareKeyService.provision(tree, master_key: "master")
      ENV["FAKE_STM32_MODE"] = "no_probe"
      fresh = make_session

      expect { live_service(fresh).run }.to raise_error(FactoryFlashing::Executor::CommandFailedError)
      expect(dead.reload).to be_failed
      expect(HardwareKey.find_by!(device_uid: tree.did).epoch).to eq(1)
      expect(fresh.reload).to be_supervisor_approved
    end

    # KEYL Королеви — кластерний KEYB: епохи в неї немає, тож і платити нічим, а мертвий прогін закрити треба.
    it "у Королеви закривається без епохи" do
      queen = create(:gateway)
      stuck = make_session(device_uid: queen.uid, state: "active", started_at: 1.hour.ago)

      expect(live_service(make_session(device_uid: queen.uid)).run.session).to be_completed
      expect(stuck.reload).to be_failed
      expect(HardwareKey.find_by!(device_uid: queen.uid).epoch).to eq(0)
    end

    it "план і чужа плата обірваного прогону не чіпають" do
      described_class.run(session: make_session, master_key_source: master_key_source,
                          executor: FactoryFlashing::Executor.new(io: StringIO.new))
      live_service(make_session(device_uid: create(:tree).did)).run

      expect(dead.reload).to be_active
    end
  end

  # Прогін, що забрав схвалення, вже міг стерти чи переписати ключі плати, а рядок сесії ніщо не запечатує: хто, що й
  # під чиїм схваленням шив, каже ланцюг аудиту — і тоді, коли прогін упав.
  describe "слід провалу в ланцюзі аудиту" do
    def failure_trail = AuditLog.where(action: "factory_flash_failed")

    it "провал після запису ключів лишає рядок з епохою, яку тепер тримає чип, і клас помилки" do
      HardwareKeyService.provision(tree, master_key: "master")
      ENV["FAKE_STM32_MODE"] = "rdp_fail"
      session = make_session
      expect { live_service(session).run }.to raise_error(FactoryFlashing::Executor::CommandFailedError)

      expect(failure_trail.sole).to have_attributes(user: operator, organization: operator.organization,
                                                    auditable: HardwareKey.find_by!(device_uid: tree.did))
      expect(failure_trail.sole.metadata).to include(
        "session_id" => session.id, "supervisor_id" => supervisor.id, "device_uid" => tree.did, "key_epoch" => 1,
        "command_count" => shim_invocations.size, "error" => "FactoryFlashing::Executor::CommandFailedError"
      )
      expect(AuditLog.verify_chain_integrity(operator.organization_id)).to include(valid: true)
    end

    it "обірваний без підсумку дістає його від сесії, що його закрила, — від імені свого оператора" do
      dead = make_session(state: "active", started_at: 1.hour.ago, operator: create(:user, :admin, organization: operator.organization))
      live_service(fresh = make_session).run

      expect(failure_trail.sole.user).to eq(dead.operator)
      expect(failure_trail.sole.metadata).to include("session_id" => dead.id, "closed_by_session_id" => fresh.id, "key_epoch" => 0)
      expect(failure_trail.sole.metadata).not_to include("command_count", "error")
    end
  end

  # Одне схвалення — один прогін, що дійшов до першої незворотної команди, — і не менше.
  describe "що витрачає схвалення" do
    let(:session) { make_session }

    it "завершений прогін: застаріла копія сесії плату вдруге не шиє" do
      stale = ProvisioningSession.find(session.id)
      live_service(session).run
      flashed = shim_invocations.grep(/ -e | -w32 /).size

      expect { live_service(stale).run }.to raise_error(described_class::PreflightError, /got completed\) — плату вже прошито/)
      expect(shim_invocations.grep(/ -e | -w32 /).size).to eq(flashed)
      expect(session.reload).to be_completed
    end

    it "провал прошивки: відкат схвалення не повертає" do
      ENV["FAKE_STM32_MODE"] = "erase_fail"
      expect { live_service(session).run }.to raise_error(FactoryFlashing::Executor::CommandFailedError)

      expect(session.reload).to have_attributes(state: "failed", master_key_check: nil)
      expect { live_service(session).run }.to raise_error(described_class::PreflightError, /got failed\) — схвалення діє на один прогін/)
    end

    it "не план: dry-run лишає сесію схваленою, і вона ж іде вживу" do
      described_class.run(session: session, master_key_source: master_key_source,
                          executor: FactoryFlashing::Executor.new(io: StringIO.new))
      expect(session.reload).to have_attributes(state: "supervisor_approved", started_at: nil, master_key_check: nil)

      expect(live_service(session).run.session).to be_completed
      # перша прошивка лишається першою: корінь нульової епохи, і попереднього ключа в неї немає
      expect(HardwareKey.find_by!(device_uid: tree.did)).to have_attributes(epoch: 0, previous_aes_key_hex: nil)
    end

    # Немає CLI, master key, зонда з таким серійником чи плати, яку чекали: стирання ще не було.
    {
      "немає CLI"                  => -> { ENV["PATH"] = "/nonexistent"; live_service(session) },
      "немає master key"           => -> { live_service(session, source: keyless(FactoryFlashing::MasterKeySource::UnavailableError)) },
      "адаптер ще не написано"     => -> { live_service(session, source: keyless(NotImplementedError)) },
      "серійник зонда хибний"      => -> { live_service(session, probe_sn: "X;rm") },
      "зонда з таким серійником немає" => -> { ENV["FAKE_STM32_MODE"] = "no_probe"; live_service(session, probe_sn: "066DFF") },
      "дерево без кластера"        => -> { tree.update_columns(cluster_id: nil); live_service(session) },
      "на джизі чужа плата"        => -> { tree.update!(silicon_uid_hex: "AAAAAAAABBBBBBBBCCCCCCCC"); live_service(session) }
    }.each do |reason, build|
      it "не відмова до стирання: #{reason}" do
        service = instance_exec(&build)

        expect { service.run }.to raise_error(Exception)
        expect(shim_invocations.grep(/ -e | -w32 /)).to be_empty
        expect(session.reload).to have_attributes(state: "supervisor_approved", error_message: nil)
        expect(AuditLog.count).to eq(0) # плати не торкались — і сліду провалу немає
      end
    end

    def keyless(error)
      instance_double(FactoryFlashing::MasterKeySource::EnvAdapter).tap do |source|
        allow(source).to receive(:fetch_master_key).and_raise(error, "no key")
      end
    end
  end

  # Хід живого прогону оператор бачить рядок за рядком, і жодного слова з `-w32` у ньому немає.
  describe "друк живого прогону" do
    { "дерево" => -> { tree.did }, "Королева" => -> { create(:gateway).uid } }.each do |kind, uid|
      it "#{kind}: рядок на кожен запуск, без даних ключів" do
        io = StringIO.new
        described_class.run(session: make_session(device_uid: instance_exec(&uid)), master_key_source: master_key_source,
                            executor: FactoryFlashing::Executor.new(dry_run: false, io: io))

        expect(io.string.lines).to all(start_with("[live] STM32_Programmer_CLI "))
        expect(io.string.lines.size).to eq(shim_invocations.size)
        written = flash_image(shim_invocations).values.uniq
        expect(written.size).to be > 10
        expect(written.select { |word| io.string.include?(word.delete_prefix("0x")) }).to be_empty
      end
    end
  end

  # [SEC.3] Залитий поточний KEYC — єдина доставка ротованого ключа Королеві,
  # тож Dual-Key Grace шлюзу закриває сесія, а не uplink (CBC без MAC ключа не
  # підтверджує — HardwareKey#coap_binary_key).
  describe "re-provision after a key rotation (Dual-Key Grace)" do
    def rotated_key_for(device)
      HardwareKeyService.provision(device, master_key: "master")
      HardwareKey.find_by!(device_uid: device.respond_to?(:did) ? device.did : device.uid).tap do |k|
        k.update!(previous_aes_key_hex: k.aes_key_hex,
                  aes_key_hex: SecureRandom.hex(k.aes_key_hex.length / 2).upcase)
      end
    end

    let(:gateway) { create(:gateway) }

    it "flashes the CURRENT KEYC into a Queen and closes her grace" do
      hw_key  = rotated_key_for(gateway)
      session = make_session(device_uid: gateway.uid)

      described_class.run(session: session,
                          executor: FactoryFlashing::Executor.new(dry_run: false, io: StringIO.new),
                          master_key_source: master_key_source)

      expect(flash_image(shim_invocations)[0x0803E044]).to eq("0x#{hw_key.aes_key_hex[0, 8]}")
      expect(hw_key.reload.previous_aes_key_hex).to be_nil
    end

    it "keeps the Queen's grace open on a dry run — nothing was flashed" do
      hw_key = rotated_key_for(gateway)

      described_class.run(session: make_session(device_uid: gateway.uid),
                          executor: FactoryFlashing::Executor.new(io: StringIO.new),
                          master_key_source: master_key_source)

      expect(hw_key.reload.previous_aes_key_hex).to be_present
    end

    # [FW.17] Re-flash дерева = re-provision у нову епоху (⚖️ 2026-09-28, 03_05 §3.8):
    # корінь K0_1, версія 0, старий ключ — у grace до першого MIC новим; журнал
    # стирається й пишеться свіжим (0x15 = приплив OTA кластера, 0x14 = 1 — якір FC, SEC.41).
    it "re-provisions a tree into a new key epoch and leaves the old key's grace to the MIC" do
      hw_key = rotated_key_for(tree)
      hw_key.update!(downlink_frame_counter: 9)
      old_current = hw_key.aes_key_hex
      tree.cluster.update!(ota_version_hiwater: 42)
      k0_e1 = HardwareKeyService.derive_lora_key(tree.did, epoch: 1, master_key: "master")

      described_class.run(session: make_session,
                          executor: FactoryFlashing::Executor.new(dry_run: false, io: StringIO.new),
                          master_key_source: master_key_source)

      # DLFC → 0 разом з епохою: свіжий журнал запису 0x12 не несе (03_05 §2.5).
      expect(hw_key.reload).to have_attributes(epoch: 1, key_version: 0, aes_key_hex: k0_e1,
                                               previous_aes_key_hex: old_current,
                                               downlink_frame_counter: 0)
      image = flash_image(shim_invocations)
      expect(image[0x0803E004]).to eq("0x#{k0_e1[0, 8]}")
      expect(image.values_at(0x0803D010, 0x0803D014)).to eq(%w[0x15A556DE 0x0000002A]) # golden 0x15 = 42
      expect(image.values_at(0x0803D018, 0x0803D01C)).to eq(%w[0x14A513D8 0x00000001]) # SEC.41: якір FC = 1
      expect(shim_invocations).to include(a_string_matching(/-e 122 123 124 125 126\z/))
    end
  end

  # [FW.17] Re-provision іде поточним master (⚖️ founder 2026-09-29, 03_06 §5): під новим це і є лік
  # компрометації з ранбука 06_04 §5.8 A.3, і рядок міняється разом із KEYL на чипі.
  it "re-provision під новим master шиє корінь із нього — рядок і KEYL разом" do
    HardwareKeyService.provision(tree, master_key: "master")
    fresh = HardwareKeyService.derive_lora_key(tree.did, epoch: 1, master_key: "master-2")

    live_service(make_session, source: instance_double(FactoryFlashing::MasterKeySource::EnvAdapter,
                                                       fetch_master_key: "master-2")).run

    expect(HardwareKey.find_by!(device_uid: tree.did).aes_key_hex).to eq(fresh)
    expect(flash_image(shim_invocations).values_at(*(0x0803E004..0x0803E010).step(4)).join.gsub("0x", "")).to eq(fresh)
  end

  # [SEC.3] KEYB і KPUB виводяться з майстра станції, а в базу не лягають: чужий майстер дійшов би до
  # «completed» мовчки. Видно його лише проти сесії, що вже дошила дерево.
  describe "майстер станції проти майстра флоту" do
    let(:foreign) { instance_double(FactoryFlashing::MasterKeySource::EnvAdapter, fetch_master_key: "master-2") }

    before { live_service(make_session).run }

    {
      "перша плата іншого кластера" => -> { create(:tree).did },
      "Королева"                    => -> { create(:gateway).uid }
    }.each do |kind, uid|
      it "#{kind}: чужий майстер — відмова до дотику, схвалення ціле" do
        session = make_session(device_uid: instance_exec(&uid))
        touched = shim_invocations.size

        expect { live_service(session, source: foreign).run }
          .to raise_error(described_class::PreflightError, /не той, під яким прошито #{tree.did}.*NEW_MASTER_ACK=#{session.device_uid}/)
        expect(shim_invocations.size).to eq(touched)
        expect(session.reload).to be_supervisor_approved
      end
    end

    it "оголошена ротація пропускає названу плату, і далі флот судять уже за нею" do
      queen = create(:gateway)
      announced = make_session(device_uid: create(:tree).did)
      live_service(announced, source: foreign, new_master_ack: announced.device_uid).run

      live_service(make_session(device_uid: queen.uid), source: foreign).run
      expect(live_service(make_session(device_uid: create(:tree).did), source: foreign).run.session).to be_completed
      expect { live_service(make_session(device_uid: create(:tree).did)).run }
        .to raise_error(described_class::PreflightError, /не той, під яким прошито/)
    end

    # Те саме дерево, перешите під оголошеним новим майстром: свідок — остання його сесія, а не перша.
    it "перешивка тієї самої плати під оголошеним майстром міняє свідка" do
      announced = make_session
      live_service(announced, source: foreign, new_master_ack: announced.device_uid).run

      expect(live_service(make_session(device_uid: create(:tree).did), source: foreign).run.session).to be_completed
    end

    # Королев при ротації шиють першими: доки їх не чули, забутий старий майстер прошив би дерево, яке їх не чує.
    it "після Королеви під новим майстром дерево під старим не шиється" do
      announced = make_session(device_uid: create(:gateway).uid)
      live_service(announced, source: foreign, new_master_ack: announced.device_uid).run

      expect { live_service(make_session(device_uid: create(:tree).did)).run }
        .to raise_error(described_class::PreflightError, /не той, під яким прошито #{announced.device_uid}/)
    end

    it "перешивка, що впала вже після запису ключів, лишає майстра, який тепер на чипі" do
      announced = make_session
      ENV["FAKE_STM32_MODE"] = "rdp_fail"
      expect { live_service(announced, source: foreign, new_master_ack: announced.device_uid).run }
        .to raise_error(FactoryFlashing::Executor::CommandFailedError)

      ENV["FAKE_STM32_MODE"] = "ok"
      expect { live_service(make_session(device_uid: create(:tree).did)).run }
        .to raise_error(described_class::PreflightError, /не той, під яким прошито #{tree.did}/)
    end

    # Ключ, якого конвеєр не писав (db/seeds, стенд), про майстра не каже нічого — навіть наймолодший.
    it "своєму майстрові не заважає молодше дерево з чужим ключем" do
      create(:hardware_key, :for_tree)

      expect(live_service(make_session(device_uid: create(:tree).did)).run.session).to be_completed
    end
  end

  # [SEC.3] Кремнієвого паспорта в Королеви немає, а `-e` стор. 124 незворотний. Впізнає її ім'я, яке завод сам і
  # пише на стор. 127; безіменну вже прошиту плату стирає лише оголошення саме цього пристрою.
  describe "Королева — чия плата на джизі" do
    let(:gateway) { create(:gateway) }

    # Плата, яку цей самий конвеєр уже прошив під `queen`: ім'я на ній — те, що записав CommandBuilder.
    def on_the_jig(queen)
      image = flash_image(FactoryFlashing::CommandBuilder.new(session: make_session, device: queen, aes_key_hex: "F" * 64,
                                                              bcast_key_hex: "B" * 32).commands)
      ENV["FAKE_STM32_KEY_PAGE"]  = "4B45594C"
      ENV["FAKE_STM32_NAME_PAGE"] = flash_dump(image, 0x0803F800, 20)
    end

    def run_live(**opts)
      described_class.run(session: make_session(device_uid: gateway.uid),
                          executor: FactoryFlashing::Executor.new(dry_run: false, io: StringIO.new),
                          master_key_source: master_key_source, **opts)
    end

    it "своя — шиється без жодного оголошення" do
      on_the_jig(gateway)

      expect(run_live(reflash_ack: nil).session).to be_completed
    end

    # Оголошення каже «перепрошити саме цей пристрій», а на джизі інший: ключі чужої Королеви воно не відчиняє.
    it "чужа — відмова ДО стирання і з оголошенням, і без, а названо обох" do
      on_the_jig(neighbour = create(:gateway))

      [ gateway.uid, nil ].each do |ack|
        expect { run_live(reflash_ack: ack) }
          .to raise_error(FactoryFlashing::Session::WrongBoardError, /На джизі Королева #{neighbour.uid}, сесія для #{gateway.uid}/)
      end
      expect(shim_invocations.grep(/ -e | -w32 /)).to be_empty
      expect(HardwareKey.where(device_uid: gateway.uid)).to be_empty
    end

    it "прошита безіменна плата без ack → відмова ДО стирання, ключ не матеріалізовано" do
      ENV["FAKE_STM32_KEY_PAGE"] = "4B45594C"

      expect { run_live(reflash_ack: nil) }
        .to raise_error(FactoryFlashing::Session::WrongBoardError, /REFLASH_ACK=#{Regexp.escape(gateway.uid)}/)
      expect(shim_invocations.grep(/ -e | -w32 /)).to be_empty
      expect(HardwareKey.where(device_uid: gateway.uid)).to be_empty
    end

    it "нечитане слово сторінки → та сама відмова (fail-closed)" do
      ENV["FAKE_STM32_KEY_PAGE"] = "??"

      expect { run_live(reflash_ack: nil) }.to raise_error(FactoryFlashing::Session::WrongBoardError, /не прочитано/)
    end

    it "прошита безіменна плата з ack саме цього uid → стирає, шиє, а pubkey відповідає прошитій сім'ї" do
      ENV["FAKE_STM32_KEY_PAGE"] = "4B45594C"

      outcome = run_live(reflash_ack: gateway.uid)

      image = flash_image(shim_invocations)
      seed_hex = (1..8).map { |i| image.fetch(0x0803E064 + (4 * i)).delete_prefix("0x") }.join
      expect(shim_invocations.grep(/ -e 124 127\z/)).not_to be_empty
      expect(Ed25519Crypto::SigningService.public_key_from_seed(seed_hex))
        .to eq(outcome.hardware_key.reload.ed25519_public_key_hex)
      # [S8b] Прошита сім'я — у ланцюг аудиту від оператора станції, тим самим ключем.
      registration = AuditLog.find_by!(action: HardwareKey::ATTESTATION_KEY_AUDIT_ACTION)
      expect(registration.metadata["public_key_hex"]).to eq(outcome.hardware_key.ed25519_public_key_hex)
      expect(registration.user_id).to eq(outcome.audit_log.user_id)
    end
  end

  # [FW.54] Wrong-board guard: шим завжди віддає g1-UID (0039002F…3634) на
  # -r32 — долю сесії вирішує кремнієвий паспорт дерева.
  describe "UID-verify (live wrong-board guard, FW.54)" do
    let(:g1_uid) { "0039002F3138511538323634" }

    it "паспорт збігається → completed, транскрипт містить -r32" do
      passport_tree = create(:tree, did: "SNET-80B12004", silicon_uid_hex: g1_uid)
      session = make_session(device_uid: passport_tree.did)

      described_class.run(
        session: session,
        executor: FactoryFlashing::Executor.new(dry_run: false, io: StringIO.new),
        master_key_source: master_key_source
      )

      expect(session.reload).to be_completed
      expect(shim_invocations).to include(a_string_matching(/-r32 0x1FFF7590/))
    end

    it "чужа плата → WrongBoardError ДО першого -w32, ключі не матеріалізовані, схвалення ціле" do
      passport_tree = create(:tree, did: "SNET-0BADF00D", silicon_uid_hex: "AAAAAAAABBBBBBBBCCCCCCCC")
      session = make_session(device_uid: passport_tree.did)

      expect {
        described_class.run(
          session: session,
          executor: FactoryFlashing::Executor.new(dry_run: false, io: StringIO.new),
          master_key_source: master_key_source
        )
      }.to raise_error(FactoryFlashing::Session::WrongBoardError, /чужа плата/)

      expect(session.reload).to be_supervisor_approved
      expect(shim_invocations.grep(/-w32/)).to be_empty
      expect(HardwareKey.where(device_uid: passport_tree.did)).to be_empty
    end
  end

  describe "verify-fail посеред послідовності (FAKE_STM32_MODE=verify_fail)" do
    it "stops at the failed write, fails the session, leaves no further invocations" do
      ENV["FAKE_STM32_MODE"] = "verify_fail"
      session = make_session

      expect {
        described_class.run(
          session: session,
          executor: FactoryFlashing::Executor.new(dry_run: false, io: StringIO.new),
          master_key_source: master_key_source
        )
      }.to raise_error(FactoryFlashing::Executor::CommandFailedError, /exit=7.*mismatch/i)

      expect(session.reload).to be_failed
      expect(session.error_message).to include("CommandFailedError")
      # error_message персиститься — даних `-w32` (ключів) у ньому немає
      expect(session.error_message).not_to match(/-w32 0x\h+ 0x\h+/)

      # Stop-on-fail: після впалого запису стор. 124 ні IWDG, ні RDP не виконувались
      log = shim_invocations
      expect(log.last).to include("-w32 0x0803E000")
      expect(log.grep(/-ob /)).to be_empty
    end
  end

  describe "RDP-крок падає (FAKE_STM32_MODE=rdp_fail)" do
    it "captures stderr from the real process in the raised error" do
      ENV["FAKE_STM32_MODE"] = "rdp_fail"
      session = make_session

      expect {
        described_class.run(
          session: session,
          executor: FactoryFlashing::Executor.new(dry_run: false, io: StringIO.new),
          master_key_source: master_key_source
        )
      }.to raise_error(FactoryFlashing::Executor::CommandFailedError, /exit=21.*Target lost/i)

      expect(session.reload).to be_failed
    end
  end

  # [FW.17] Провал ПІСЛЯ запису KEYL: плата вже живе під коренем нової епохи й передає під ним,
  # тож відкочена епоха дала б повторові ТОЙ САМИЙ ключ зі скинутим якорем FC — повтор нонса CCM.
  describe "повтор після провалу: ключ, що пішов на чип, удруге не шиється" do
    def run_mode(mode)
      ENV["FAKE_STM32_MODE"] = mode
      described_class.run(session: make_session,
                          executor: FactoryFlashing::Executor.new(dry_run: false, io: StringIO.new),
                          master_key_source: master_key_source)
    end

    def flashed_keyl
      flash_image(shim_invocations).values_at(*(0x0803E004..0x0803E010).step(4)).join.gsub("0x", "")
    end

    def key_row = HardwareKey.find_by(device_uid: tree.did)

    %w[rdp_fail verify_fail].each do |mode|
      it "re-provision, #{mode}: рядок лишає епоху чипа, а повтор бере наступну" do
        HardwareKeyService.provision(tree, master_key: "master")

        expect { run_mode(mode) }.to raise_error(FactoryFlashing::Executor::CommandFailedError)
        first = flashed_keyl
        expect(key_row).to have_attributes(epoch: 1, aes_key_hex: first)

        run_mode("ok")
        expect(flashed_keyl).not_to eq(first)
        expect(key_row).to have_attributes(epoch: 2, aes_key_hex: flashed_keyl, previous_aes_key_hex: first)
      end
    end

    it "перший провіжн: ключ чипа матеріалізується, а повтор — уже епоха 1" do
      expect { run_mode("rdp_fail") }.to raise_error(FactoryFlashing::Executor::CommandFailedError)
      first = flashed_keyl
      expect(key_row).to have_attributes(epoch: 0, aes_key_hex: first)

      run_mode("ok")
      expect(flashed_keyl).not_to eq(first)
      expect(key_row.epoch).to eq(1)
    end

    # Сигнал приходить посеред САМОГО запису: чи встиг CLI дописати сторінку, чи впав разом із нами,
    # ми не знаємо — коду виходу немає. SIGHUP — закрите вікно термінала; ні він, ні SIGTERM не
    # StandardError і не Interrupt.
    [ Interrupt.new(""), SignalException.new("SIGHUP"), SignalException.new("SIGTERM") ].each do |signal|
      it "#{signal.class} #{signal.message} посеред запису KEYL — той самий провал, ключ чипа в рядку" do
        allow(Open3).to receive(:capture3).and_wrap_original do |original, command|
          original.call(command).tap { raise signal if command.include?(" -w32 0x0803E000 ") }
        end

        expect { run_mode("ok") }.to raise_error(signal.class)
        expect(key_row.aes_key_hex).to eq(flashed_keyl)
        expect(ProvisioningSession.last).to be_failed
      end
    end

    # На екрані після Ctrl-C нічого не ворухнулось — і його тиснуть удруге. Сигнал тут справжній і
    # влучає рівно в запис про перший. Монітор з'єднання, який ставлять лише транзакційні фікстури,
    # відкриває сигнали наново всередині транзакції (у проді там NullLock), тож тут його вимкнено.
    describe "другий сигнал" do
      self.lock_threads = false

      # Маска не глушить першого: поки біжить CLI, Ctrl-C спиняє прогін, а не чекає його кінця.
      it "…а перший, поки біжить CLI, спиняє прогін одразу" do
        allow(Open3).to receive(:capture3).and_wrap_original do |original, command|
          if command.include?(" -e ")
            Process.kill("TERM", Process.pid)
            sleep 0.05
          end
          original.call(command)
        end

        expect { live_service(make_session).run }.to raise_error(SignalException, /SIGTERM/)
        expect(shim_invocations.grep(/ -w32 /)).to be_empty
        expect(ProvisioningSession.last).to be_failed
      end

      it "запису про перший не обриває: ключ чипа й провал уже в базі, коли він виходить назовні" do
        ENV["FAKE_STM32_MODE"] = "rdp_fail"
        service = live_service(make_session)
        allow(service).to receive(:keep_flashed_keys!).and_wrap_original do |original|
          Process.kill("TERM", Process.pid)
          sleep 0.05
          original.call
        end

        expect { service.run }.to raise_error(SignalException, /SIGTERM/)
        expect(key_row&.aes_key_hex).to eq(flashed_keyl)
        expect(ProvisioningSession.last).to be_failed
      end
    end

    # Відкат бази з бекапу забуває епоху чипа, а деривація детермінована: «наступна» за рядком епоха — та,
    # що вже на чипі. Підлогу називає людина, бо в базі її більше немає ніде (06_06 §5.8).
    describe "після відкату бази" do
      around do |example|
        example.run
      ensure
        ENV.delete("EPOCH_FLOOR")
      end

      it "підлога веде дерево повз епоху, яку чип уже тримає, і grace старим ключем не відкриває" do
        HardwareKeyService.provision(tree, master_key: "master")
        backup = key_row.attributes.except("id", "created_at", "updated_at")
        run_mode("ok")
        on_chip = flashed_keyl
        key_row.update_columns(backup)

        ENV["EPOCH_FLOOR"] = "100"
        run_mode("ok")
        expect(flashed_keyl).not_to eq(on_chip)
        expect(key_row).to have_attributes(epoch: 100, aes_key_hex: flashed_keyl, previous_aes_key_hex: nil)
      end

      it "дерево, чийого рядка бекап не знає, теж не дістає кореня нульової епохи вдруге" do
        run_mode("ok")
        on_chip = flashed_keyl
        key_row.delete

        ENV["EPOCH_FLOOR"] = "100"
        run_mode("ok")
        expect(flashed_keyl).not_to eq(on_chip)
        expect(key_row).to have_attributes(epoch: 100, aes_key_hex: flashed_keyl, previous_aes_key_hex: nil)
      end
    end

    it "провал ДО запису ключів епохи не чіпає — на чипі досі старий" do
      HardwareKeyService.provision(tree, master_key: "master")

      expect { run_mode("erase_fail") }.to raise_error(FactoryFlashing::Executor::CommandFailedError)
      expect(key_row).to have_attributes(epoch: 0, previous_aes_key_hex: nil)
    end

    # Виняток ПІСЛЯ коміту (збій сповіщення) — не провал прошивки: другий підйом епохи оглушив би вузол.
    it "завершеної сесії не дошиває: епоха лишається та, що на чипі" do
      HardwareKeyService.provision(tree, master_key: "master")
      service = described_class.new(session: make_session, device: tree, master_key_source: master_key_source,
                                    executor: FactoryFlashing::Executor.new(dry_run: false, io: StringIO.new))
      service.run

      service.send(:capture_failure, StandardError.new("redis down after commit"))
      expect(key_row).to have_attributes(epoch: 1, aes_key_hex: flashed_keyl)
    end
  end
end
