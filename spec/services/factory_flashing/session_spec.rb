# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe FactoryFlashing::Session do
  let(:operator)    { create(:user, :super_admin) }
  let(:supervisor)  { create(:user, :admin, organization: operator.organization) }
  let(:tree)        { create(:tree) }
  let(:executor)    { FactoryFlashing::Executor.new(io: StringIO.new) } # dry-run by default
  let(:master_key_source) do
    instance_double(FactoryFlashing::MasterKeySource::EnvAdapter).tap do |dbl|
      allow(dbl).to receive(:fetch_master_key).and_return("master")
    end
  end

  def make_session(state: "supervisor_approved", **overrides)
    create(:provisioning_session,
           operator: operator, supervisor: supervisor,
           device_uid: tree.did, state: state,
           supervisor_approved_at: Time.current,
           **overrides)
  end

  describe "happy path — Гілка A Tree (dry-run)" do
    let!(:session) { make_session(gilka: "A") }

    it "leaves the session approved and the key unwritten, emits commands, writes AuditLog" do
      outcome = described_class.run(
        session: session, executor: executor, master_key_source: master_key_source
      )

      # план плати не торкається, тож і схвалення не витрачає
      expect(session.reload).to have_attributes(state: "supervisor_approved", started_at: nil, error_message: nil)
      # рядок ключа описував би чип, якого ще не прошито, і жива прошивка пішла б уже епохою 1
      expect(HardwareKey.where(device_uid: tree.did)).to be_empty
      expect(outcome.hardware_key.aes_key_hex).to eq(HardwareKeyService.derive_lora_key(tree.did, master_key: "master"))
      expect(outcome.transcript.size).to be > 1
      expect(outcome.transcript.first.command).to include("STM32_Programmer_CLI -c port=SWD")
      expect(outcome.audit_log).to be_persisted
      expect(outcome.audit_log).to have_attributes(action: "factory_flash", auditable_type: nil, auditable_id: nil)
      # план, не монтаж: у хроніці дерева від нього нічого немає
      expect(MaintenanceRecord.where(maintainable: tree)).to be_empty
    end
  end

  # [L1 QATT] Голос Королеви: Гілка-A Gateway отримує EDSK-сім'ю, у БД — лише pubkey
  describe "happy path — Гілка A Gateway (голос Королеви)" do
    let(:gateway)   { create(:gateway) }
    let!(:session)  { make_session(gilka: "A", device_uid: gateway.uid) }

    # Dry-run нічого не прошиває: план несе EDSK-блок, але pubkey уже прошитої
    # Королеви не чіпає — інакше її L1-підписи перестали б верифікуватися, а сім'я
    # жила б лише в плані. Звірка «прошита сім'я ⟷ pubkey» — live-шлях
    # (session_run_execute_path_spec).
    it "план шиє EDSK-блок, але pubkey прошитої Королеви лишає як є" do
      HardwareKeyService.provision(gateway, master_key: "master")
      HardwareKey.find_by!(device_uid: gateway.uid).update!(ed25519_public_key_hex: "ab" * 32)

      outcome = described_class.run(
        session: session, executor: executor, master_key_source: master_key_source
      )

      expect(flash_image(outcome.transcript.map(&:command))[0x0803E064]).to eq("0x4544534B") # EDSK magic
      expect(outcome.hardware_key.reload.ed25519_public_key_hex).to eq("ab" * 32)
    end

    # Журнал Flash-KV — річ дерева (ратчет, DLFC, приплив OTA): Королеві його не пишуть.
    it "перший провіжн Королеви не несе журналу дерева" do
      commands = described_class.run(session: session, executor: executor,
                                     master_key_source: master_key_source).transcript.map(&:command)

      expect(commands).not_to include(a_string_matching(/ -e 122 /))
      expect(flash_image(commands).keys).to all(be >= 0x0803E000)
    end

    it "НЕ персистить сиру сім'ю в AuditLog (metadata без байтів ключів)" do
      outcome = described_class.run(
        session: session, executor: executor, master_key_source: master_key_source
      )
      expect(outcome.audit_log.metadata.to_json).not_to include("0x4544534B")
    end
  end

  describe "happy path — Гілка B Tree" do
    let!(:session) { make_session(gilka: "B", se_serial_hex: "0123456789ABCDEF01") }

    # [SE050-MIGRATION, ⚖️ делеговано 2026-09-27] KEYL іде SWD-записом у Protected
    # Flash, як у Гілці A; SE-транскрипт несе лише ідентичність, Slot 0 — reserved.
    it "writes KEYL through SWD and leaves SE Slot 0 unwritten" do
      outcome = described_class.run(
        session: session, executor: executor, master_key_source: master_key_source
      )
      expect(outcome.transcript.map(&:command)).to include(a_string_matching(/-w32 0x0803E000 0x4B45594C/))
      expect(outcome.se_transcript).to be_a(FactoryFlashing::SecureElementProvisioner::Result)
      expect(outcome.se_transcript.statements).not_to include(a_string_matching(/atcab_write_zone\(ATCA_ZONE_DATA, 0,/))
    end
  end

  describe "preflight" do
    it "refuses to run when session is :pending (no supervisor approval) and leaves it pending" do
      session = make_session(state: "pending", supervisor_approved_at: nil)
      expect {
        described_class.run(session: session, executor: executor, master_key_source: master_key_source)
      }.to raise_error(described_class::PreflightError, /supervisor_approved \(got pending\) — спершу rake factory:approve\z/)
      expect(session.reload).to be_pending
    end

    it "threads the station's ST-LINK serial into every line it runs, the passport read included [SEC.3]" do
      session = make_session(gilka: "A")
      outcome = described_class.run(session: session, executor: executor, master_key_source: master_key_source,
                                    probe_sn: "066DFF485550755187121832")
      expect(outcome.transcript.map(&:command)).to all(include(" sn=066DFF485550755187121832 "))
    end

    it "refuses to run when device cannot be located" do
      session = make_session(device_uid: "SNET-DEADBEEF") # tree not created
      expect {
        described_class.run(session: session, executor: executor, master_key_source: master_key_source)
      }.to raise_error(described_class::PreflightError, /not found/)
    end

    it "refuses a tree decommissioned between the approval and the run" do
      session = make_session(gilka: "A")
      tree.decommission!

      expect {
        described_class.run(session: session, executor: executor, master_key_source: master_key_source)
      }.to raise_error(FactoryFlashing::TreeResolver::PlacementError, /removed/)
      expect(executor.results).to be_empty
      expect(session.reload).to be_supervisor_approved
    end

    # [FW.17] Re-provision дерева = нова епоха ключа (⚖️ 2026-09-28, 03_05 §3.8). Dry-run
    # лише ПЛАНУЄ: епоха, піднята в БД без прошитого чипа, оглушила б вузол.
    it "plans a re-provision of a ratcheted tree into epoch 1 without touching the key row" do
      HardwareKeyService.provision(tree, master_key: "master")
      key = HardwareKey.find_by!(device_uid: tree.did)
      k_v = SecureRandom.hex(16).upcase
      key.update!(aes_key_hex: k_v, key_version: 2)
      k0_e1 = HardwareKeyService.derive_lora_key(tree.did, epoch: 1, master_key: "master")

      outcome = described_class.run(session: make_session(gilka: "A"), executor: executor,
                                    master_key_source: master_key_source)
      commands = outcome.transcript.map(&:command)

      expect(key.reload).to have_attributes(epoch: 0, key_version: 2, aes_key_hex: k_v, previous_aes_key_hex: nil)
      expect(flash_image(commands)[0x0803E004]).to eq("0x#{k0_e1[0, 8]}") # KEYL = корінь нової епохи
      expect(commands).to include(a_string_matching(/ -e 122 123 124 125 126\z/))
      expect(flash_image(commands)[0x0803D004]).to eq("0x534B5631") # журнал: SKV1 на стор. 122
      expect(outcome.audit_log.metadata).to include("key_epoch" => 1, "dry_run" => true)
    end

# [FW.17] K_seed поточним master (⚖️ founder 2026-09-29): dry-run ПЛАНУЄ новий сід у
# LSED, а рядок лишає — інакше план і пристрій розійшлися б на першому ж живому прогоні.
it "plans a new-master K_seed into LSED on a dry run and leaves the row's seed" do
  HardwareKeyService.provision(tree, master_key: "master")
  old_seed = HardwareKey.find_by!(device_uid: tree.did).lorenz_seed_hex
  new_seed = SilkenNet::SeedDerivation.derive_seed(tree.did, master_key: "master-2")
  source = instance_double(FactoryFlashing::MasterKeySource::EnvAdapter, fetch_master_key: "master-2")

  commands = described_class.run(session: make_session(gilka: "A"), executor: executor,
                                 master_key_source: source).transcript.map(&:command)

  expect(flash_image(commands)[0x0803E018]).to eq("0x#{new_seed[0, 8]}")
  expect(HardwareKey.find_by!(device_uid: tree.did).lorenz_seed_hex).to eq(old_seed)
end

    # [FW.17] Свіжий журнал і на ПЕРШОМУ провіжні дерева (⚖️ founder 2026-09-29, 03_06 §5):
    # плата зі стенда несе чужий журнал, і вціліла версія 0x13 чи DLFC 0x12 оглушили б вузол.
    it "keeps a first provision on epoch 0 and still writes a fresh journal" do
      outcome = described_class.run(session: make_session(gilka: "A"), executor: executor,
                                    master_key_source: master_key_source)
      commands = outcome.transcript.map(&:command)

      expect(outcome.hardware_key.epoch).to eq(0)
      expect(commands).to include(a_string_matching(/ -e 122 123 124 125 126\z/))
      expect(flash_image(commands)[0x0803D004]).to eq("0x534B5631") # журнал: SKV1 на стор. 122
    end

    it "surfaces MasterKeySource::UnavailableError before opening the transaction" do
      bad_source = instance_double(FactoryFlashing::MasterKeySource::EnvAdapter)
      allow(bad_source).to receive(:fetch_master_key)
        .and_raise(FactoryFlashing::MasterKeySource::UnavailableError, "blank")
      session = make_session(gilka: "A")
      expect {
        described_class.run(session: session, executor: executor, master_key_source: bad_source)
      }.to raise_error(FactoryFlashing::MasterKeySource::UnavailableError)
      expect(HardwareKey.where(device_uid: session.device_uid)).to be_empty
    end
  end

  # [FW.54] verify_silicon_uid! parse-fail: маємо що звіряти (паспорт є,
  # live-режим), але read не розпарсився — відмова записом, не пишемо наосліп.
  describe "wrong-board guard: UID-read не розпарсився" do
    it "raises WrongBoardError (порожні results / stdout без адресного рядка)" do
      passport_tree = create(:tree, silicon_uid_hex: "0039002F3138511538323634")
      session = make_session(device_uid: passport_tree.did)
      live_executor = instance_double(FactoryFlashing::Executor, dry_run?: false, results: [])
      service = described_class.new(session: session, device: passport_tree,
                                    executor: live_executor, master_key_source: master_key_source)

      expect {
        service.send(:verify_silicon_uid!)
      }.to raise_error(described_class::WrongBoardError, /не розпарсився/)
    end

    # Сусідній рядок того самого виводу — сторінка ключів чужої плати; у відмову він не йде.
    it "показує з виводу лише рядок UID" do
      passport_tree = create(:tree, silicon_uid_hex: "0039002F3138511538323634")
      read = FactoryFlashing::Executor::Result.new(command: "-r32", status: 0, stderr: "",
                                                   stdout: "0x1FFF7590 : 0039002F\n0x0803E000 : 4B45594C DEADBEEF\n")
      live_executor = instance_double(FactoryFlashing::Executor, dry_run?: false, results: [ read ])
      service = described_class.new(session: make_session(device_uid: passport_tree.did), device: passport_tree,
                                    executor: live_executor, master_key_source: master_key_source)

      expect { service.send(:verify_silicon_uid!) }.to raise_error(described_class::WrongBoardError) { |error|
        expect(error.message).to end_with("0x1FFF7590 : 0039002F")
        expect(error.message).not_to match(/DEADBEEF|4B45594C/)
      }
    end
  end

  describe "failure recovery" do
    let!(:session) { make_session(gilka: "A") }

    it "rolls back HardwareKey/audit writes when a flash command fails" do
      live = FactoryFlashing::Executor.new(io: StringIO.new, dry_run: false)
      allow(live).to receive(:run) do |commands|
        raise FactoryFlashing::Executor::CommandFailedError, "erase refused" if commands.any? { |c| c.include?(" -e ") }
      end

      expect {
        described_class.run(session: session, executor: live, master_key_source: master_key_source, reflash_ack: tree.did)
      }.to raise_error(FactoryFlashing::Executor::CommandFailedError)

      expect(session.reload).to have_attributes(state: "failed", error_message: /erase refused/)
      expect(HardwareKey.where(device_uid: session.device_uid)).to be_empty
      expect(AuditLog.sole).to have_attributes(action: "factory_flash_failed", auditable_type: nil)
    end
  end

  describe "Zero-Trust" do
    let!(:session) { make_session(gilka: "A") }

    it "never returns the raw master key in Outcome" do
      outcome = described_class.run(
        session: session, executor: executor, master_key_source: master_key_source
      )
      expect(outcome.to_h.values.compact.to_s).not_to include("master")
    end
  end

  # [SEC.3 DI] Доказ, що адаптерний ключ реально живить деривацію: до
  # DI-рефакторингу деривація читала ENV-пін, ігноруючи MasterKeySource.
  describe "master-key DI — adapter key feeds derivation [SEC.3]" do
    let(:di_key) { "di-alive-proof-master-key-distinct" }
    let(:di_source) do
      instance_double(FactoryFlashing::MasterKeySource::EnvAdapter).tap do |dbl|
        allow(dbl).to receive(:fetch_master_key).and_return(di_key)
      end
    end

    it "Гілка A: HardwareKey ключі деривовані з адаптерного ключа, не з ENV" do
      session = make_session(gilka: "A")
      outcome = described_class.run(
        session: session, executor: executor, master_key_source: di_source
      )

      hw = outcome.hardware_key
      expect(hw.aes_key_hex).not_to eq(HardwareKeyService.derive_lora_key(tree.did))
      oracle = OpenSSL::KDF.hkdf(
        di_key, salt: tree.did, info: HardwareKeyService::LORA_HKDF_INFO,
        length: HardwareKeyService::LORA_KEY_SIZE_BYTES, hash: "SHA256"
      ).unpack1("H*").upcase
      expect(hw.aes_key_hex).to eq(oracle)

      expect(hw.lorenz_seed_hex).not_to eq(SilkenNet::SeedDerivation.derive_seed(tree.did))
      expect(hw.lorenz_seed_hex).to eq(
        SilkenNet::SeedDerivation.derive_seed(tree.did, master_key: di_key)
      )
    end

    it "Гілка B: обидва OTA call-sites отримують адаптерний ключ" do
      session = make_session(gilka: "B", se_serial_hex: "0123456789ABCDEF01")
      allow(OtaSealKeyService).to receive(:public_key_hex_for)
        .with(tree.cluster_id, master_key: di_key).and_call_original

      described_class.run(session: session, executor: executor, master_key_source: di_source)

      expect(OtaSealKeyService).to have_received(:public_key_hex_for)
        .with(tree.cluster_id, master_key: di_key).at_least(:once)
    end
  end

  describe "Гілка B + Gateway device — ATCA provisioning skipped" do
    let(:gateway) { create(:gateway) }
    let!(:session) do
      make_session(gilka: "B", device_uid: gateway.uid, se_serial_hex: "0123456789ABCDEF01")
    end

    it "completes without running SecureElementProvisioner (gateway has no ATCA chip)" do
      allow(FactoryFlashing::SecureElementProvisioner).to receive(:new)
      outcome = described_class.run(
        session: session, executor: executor, master_key_source: master_key_source
      )
      expect(FactoryFlashing::SecureElementProvisioner).not_to have_received(:new)
      expect(outcome.transcript).not_to be_empty
      expect(outcome.se_transcript).to be_nil
    end

    # Без SE Гілка B для Королеви = Гілка A: доти Gilka-B Королева не мала навіть KEYC
    # (цегла) і EDSK (мовчазний L0).
    it "still writes her KEYC and her QATT voice (EDSK)" do
      outcome = described_class.run(
        session: session, executor: executor, master_key_source: master_key_source
      )
      image = flash_image(outcome.transcript.map(&:command))
      expect(image.values_at(0x0803E040, 0x0803E064)).to eq(%w[0x4B455943 0x4544534B]) # KEYC · EDSK
      # план, не прошивка: pubkey голосу пишеться лише живим прогоном
      expect(outcome.hardware_key.ed25519_public_key_hex).to be_nil
    end
  end

  describe "capture_failure edges" do
    let!(:session) { make_session(gilka: "A") }

    def build_service(src = master_key_source)
      described_class.new(session: session, device: nil, executor: executor, master_key_source: src)
    end

    it "does not re-fail an already-failed session (idempotent)" do
      session.update!(state: "supervisor_approved")
      session.fail_with!("prior reason")
      expect(session.reload).to be_failed

      service = build_service
      # Direct invocation — preflight would otherwise block a failed row.
      expect {
        service.send(:capture_failure, StandardError.new("late boom"))
      }.not_to(change { session.reload.error_message })
    end

    # Так виглядає інстанс, коли транзакцію відкотило ПІСЛЯ `complete!` (впав сам COMMIT): у
    # пам'яті `completed`, ще й незбережене — AR повертає атрибути як зміни. Точка збереження
    # транзакційної фікстури цього не робить, тож стан виставлено руками.
    it "records the failure on an instance the rollback left dirty" do
      session.start!
      session.assign_attributes(state: "completed", completed_at: Time.current)

      build_service.send(:capture_failure, StandardError.new("commit lost"))

      expect(ProvisioningSession.find(session.id)).to have_attributes(state: "failed", error_message: /commit lost/)
    end

    it "never overwrites a completed session with a failure" do
      session.start!
      ProvisioningSession.find(session.id).complete!

      allow(Rails.logger).to receive(:error)

      build_service.send(:capture_failure, StandardError.new("notification failed after the commit"))

      expect(ProvisioningSession.find(session.id)).to have_attributes(state: "completed", error_message: nil)
      # записувати нічого — і лог не кричить, ніби запис не вдався
      expect(Rails.logger).not_to have_received(:error)
    end

    it "logs (does not re-raise) when persisting the failure itself raises" do
      service = build_service
      allow(session).to receive(:may_fail_with?).and_return(true)
      allow(session).to receive(:fail_with!).and_raise(ActiveRecord::StatementInvalid, "db down")
      service.instance_variable_set(:@session, session)

      allow(Rails.logger).to receive(:error).with(a_string_matching(/Could not record session failure.*db down/))

      expect {
        service.send(:capture_failure, StandardError.new("boom"))
      }.not_to raise_error

      expect(Rails.logger).to have_received(:error).with(a_string_matching(/Could not record session failure.*db down/))
    end
  end
end
