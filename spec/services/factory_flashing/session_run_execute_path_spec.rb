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
# Сценарії шима керуються ENV: FAKE_STM32_MODE = ok | verify_fail | rdp_fail | erase_fail;
# FAKE_STM32_KEY_PAGE — перше слово стор. 124 у preflight (дефолт FFFFFFFF = чиста).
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
      case "$FAKE_STM32_MODE" in
        verify_fail)
          case "$@" in
            *"-w32 0x0803E000"*) echo "Error: Data mismatch found at 0x0803E014" >&2; exit 7;;
          esac;;
        rdp_fail)
          case "$@" in
            *"-ob RDP="*) echo "Error: Target lost connection during option-bytes" >&2; exit 21;;
          esac;;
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
      begin
        ENV["PATH"] = "#{dir}#{File::PATH_SEPARATOR}#{orig_path}"
        ENV["FAKE_STM32_LOG"] = File.join(dir, "invocations.log")
        ENV["FAKE_STM32_MODE"] = "ok"
        ENV.delete("FAKE_STM32_KEY_PAGE")
        example.run
      ensure
        ENV["PATH"] = orig_path
        ENV["FAKE_STM32_MODE"] = orig_mode
        ENV["FAKE_STM32_LOG"] = orig_log
        ENV["FAKE_STM32_KEY_PAGE"] = orig_page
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
  end

  # [SEC.3] Одне схвалення — один прогін: сесію забирає окрема закомічена транзакція ДО першого
  # дотику до плати, тож ні другий процес, ні відкат першого схвалення вдруге не використають.
  describe "суперник тієї самої сесії" do
    def live_service(session, source: master_key_source)
      described_class.new(session: session, device: nil, master_key_source: source,
                          executor: FactoryFlashing::Executor.new(dry_run: false, io: StringIO.new))
    end

    let(:session) { make_session }
    let!(:stale)  { ProvisioningSession.find(session.id) }

    it "після завершеного прогону не шиє плату вдруге й не чіпає completed" do
      live_service(session).run
      flashed = shim_invocations.size
      ENV["FAKE_STM32_MODE"] = "rdp_fail" # на L1 друга серія впала б — і переписала б підсумок

      expect { live_service(stale).run }.to raise_error(described_class::PreflightError, /got completed/)

      expect(shim_invocations.size).to eq(flashed)
      expect(session.reload).to be_completed
    end

    # Найгірша мить — між відкатом першого і його записом про провал. Другого з'єднання фікстура
    # не дає, тож суперника запущено рівно там.
    def run_rival_while_failing(source)
      ENV["FAKE_STM32_MODE"] = "rdp_fail"
      first = live_service(session)
      rival_error = nil
      allow(first).to receive(:capture_failure).and_wrap_original do |original, error|
        live_service(stale, source: source).run
      rescue StandardError => e
        rival_error = e
        original.call(error)
      end

      expect { first.run }.to raise_error(FactoryFlashing::Executor::CommandFailedError)
      rival_error
    end

    it "не виконує те саме схвалення, коли перший прогін упав" do
      expect(run_rival_while_failing(master_key_source)).to be_a(described_class::PreflightError)

      expect(shim_invocations.grep(/-r32 0x1FFF7590/).size).to eq(1)
      expect(session.reload).to be_failed
    end

    # Без PROVISIONING_MASTER_KEY суперник падав ще в preflight і першим писав `failed` — а ключ,
    # який перший уже поклав на чип, до бази не доходив.
    it "не пише провалу замість того, хто шив, — ключ чипа доходить до бази" do
      keyless = instance_double(FactoryFlashing::MasterKeySource::EnvAdapter)
      allow(keyless).to receive(:fetch_master_key).and_raise(FactoryFlashing::MasterKeySource::UnavailableError, "blank")

      expect(run_rival_while_failing(keyless)).to be_a(described_class::PreflightError)

      expect(session.reload.error_message).to include("CommandFailedError")
      expect(flash_image(shim_invocations)[0x0803E004])
        .to eq("0x#{HardwareKey.find_by!(device_uid: tree.did).aes_key_hex[0, 8]}")
    end

    # SIGKILL чи живлення хоста: сесію забрано, підсумку не написав ніхто.
    it "прогін, убитий після заявки, продовжити не можна, а нова сесія тієї самої плати проходить" do
      live_service(session).send(:claim!)

      expect { live_service(stale).run }
        .to raise_error(described_class::PreflightError, /got active.*нова сесія \(rake factory:flash\).*прогін убито/)
      expect(shim_invocations).to be_empty
      expect(session.reload).to be_active

      expect(live_service(make_session).run.session).to be_completed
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

# [FW.17] K_seed на re-provision — поточним master (⚖️ founder 2026-09-29, 03_06 §5):
# під незмінним master крок ідемпотентний, під новим — лік компрометації з ранбука
# 06_04 §5.8 A.3. Рядок і LSED міняються разом лише в живому прогоні.
describe "K_seed на re-provision дерева" do
  def run_with_master(master)
    source = instance_double(FactoryFlashing::MasterKeySource::EnvAdapter, fetch_master_key: master)
    described_class.run(session: make_session,
                        executor: FactoryFlashing::Executor.new(dry_run: false, io: StringIO.new),
                        master_key_source: source)
  end

  before { HardwareKeyService.provision(tree, master_key: "master") }

  it "під тим самим master лишає той самий сід — у рядку й у LSED" do
    seed = HardwareKey.find_by!(device_uid: tree.did).lorenz_seed_hex

    run_with_master("master")

    expect(HardwareKey.find_by!(device_uid: tree.did).lorenz_seed_hex).to eq(seed)
    expect(flash_image(shim_invocations)[0x0803E018]).to eq("0x#{seed[0, 8]}")
  end

  it "під новим master передеривовує сід — рядок і LSED разом" do
    old_seed = HardwareKey.find_by!(device_uid: tree.did).lorenz_seed_hex
    new_seed = SilkenNet::SeedDerivation.derive_seed(tree.did, master_key: "master-2")

    run_with_master("master-2")

    expect(new_seed).not_to eq(old_seed)
    expect(HardwareKey.find_by!(device_uid: tree.did).lorenz_seed_hex).to eq(new_seed)
    expect(flash_image(shim_invocations)[0x0803E018]).to eq("0x#{new_seed[0, 8]}")
  end
end

  # [SEC.3] Королеву за чипом конвеєр не впізнає (паспорта немає), а `-e` стор. 124
  # незворотний: уже прошиту плату стирає лише оголошення саме цього пристрою.
  describe "Королева без паспорта — стирання лише чистої плати або за REFLASH_ACK" do
    let(:gateway) { create(:gateway) }

    def run_live(**opts)
      described_class.run(session: make_session(device_uid: gateway.uid),
                          executor: FactoryFlashing::Executor.new(dry_run: false, io: StringIO.new),
                          master_key_source: master_key_source, **opts)
    end

    it "прошита плата без ack → відмова ДО стирання, ключ не матеріалізовано" do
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

    it "прошита плата з ack саме цього uid → стирає, шиє, а pubkey відповідає прошитій сім'ї" do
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

    it "чужа плата → WrongBoardError ДО першого -w32, сесія failed, ключі не матеріалізовані" do
      passport_tree = create(:tree, did: "SNET-0BADF00D", silicon_uid_hex: "AAAAAAAABBBBBBBBCCCCCCCC")
      session = make_session(device_uid: passport_tree.did)

      expect {
        described_class.run(
          session: session,
          executor: FactoryFlashing::Executor.new(dry_run: false, io: StringIO.new),
          master_key_source: master_key_source
        )
      }.to raise_error(FactoryFlashing::Session::WrongBoardError, /чужа плата/)

      expect(session.reload).to be_failed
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

    # Сигнал приходить посеред САМОГО запису: CLI дописує сторінку (Open3 дочікується дитини), а
    # коду виходу ми вже не бачимо. SIGHUP — закрите вікно термінала; ні він, ні SIGTERM не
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
