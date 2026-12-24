# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"
require "rake"

# [SEC.3] End-to-end Factory Flashing exercise — exercises the Rake-task
# trio (flash → approve → execute) against an in-memory dry-run executor
# and verifies firmware-equivalence with the public provisioning HKDF.
#
# We bypass the real `STM32_Programmer_CLI` subprocess via the dry-run
# Executor (default). The "did the right key land in HardwareKey?" check
# replays `HardwareKeyService.derive_lora_key(device_uid)` and asserts it
# matches `HardwareKey#aes_key_hex` byte-for-byte — i.e. exactly what
# firmware would derive from the same PROVISIONING_MASTER_KEY.
RSpec.describe "Factory Flashing E2E (Rake trio)", :aggregate_failures do
  # Rake task registry is process-global, not per-spec DB state, so loading
  # it once across the file is safe. We use Rails.application.load_tasks to
  # populate the default Rake.application (lib/tasks/*.rake) idempotently —
  # subsequent calls become no-ops because each .rake file is already in
  # $LOADED_FEATURES.
  before do
    Rails.application.load_tasks unless Rake::Task.task_defined?("factory:flash")
  end

  # The default spec_helper master key is intentionally on the WeakKeyDetector
  # placeholder list (SEC.9). For E2E flows that exercise the real EnvAdapter
  # we need a "strong-looking" key — SecureRandom hex passes both the
  # placeholder and degenerate-pattern checks.
  around do |example|
    original = ENV["PROVISIONING_MASTER_KEY"]
    ENV["PROVISIONING_MASTER_KEY"] = SecureRandom.hex(32)
    example.run
  ensure
    ENV["PROVISIONING_MASTER_KEY"] = original
  end

  let(:operator)   { create(:user, :super_admin) }
  # [SEC.3] Схвалення — пароль + TOTP, тож супервайзер мусить мати активний MFA
  let(:supervisor) do
    create(:user, :admin, organization: operator.organization,
                          otp_secret: ROTP::Base32.random, otp_required_for_login: true)
  end
  let(:supervisor_otp) { ROTP::TOTP.new(supervisor.otp_secret).now }
  # golden g1: UID → SNET-80B12004 (did_derivation_spec ↔ test_did_derive.c)
  let(:g1_uid) { "0039002F3138511538323634" }
  # [FW.54] Дерево з кремнієвим паспортом — re-flash по DID легальний
  let(:tree) { create(:tree, did: "SNET-80B12004", silicon_uid_hex: g1_uid) }

  def invoke(task_name, *args)
    Rake::Task[task_name].reenable
    Rake::Task[task_name].invoke(*args)
  end

  # [SEC.3] Супервайзер схвалює ВЛАСНИМ паролем + поточним TOTP (2-Person Rule, ⚖️ 2026-09-28)
  def supervisor_credentials!(password: "password12345", otp: supervisor_otp)
    ENV["SUPERVISOR_PASSWORD"] = password
    ENV["SUPERVISOR_OTP"]      = otp
  end

  after do
    ENV.delete("SUPERVISOR_PASSWORD")
    ENV.delete("SUPERVISOR_OTP")
    ENV.delete("CLUSTER_ID")
    ENV.delete("TREE_FAMILY_ID")
    ENV.delete("RDP_LEVEL")
  end

  it "flash(UID) → approve → execute: one-pass — Tree створено з деривованим DID, ключі derivation-matching" do
    operator; supervisor
    cluster = create(:cluster)

    # Stub STDOUT so rake `puts` doesn't pollute spec output.
    allow($stdout).to receive(:puts)

    # [FW.54] У позиції device_uid — 24-hex кремнієвий UID; резолвер створює
    # Tree (CLUSTER_ID/TREE_FAMILY_ID env) і сесія отримує деривований DID.
    ENV["CLUSTER_ID"]     = cluster.id.to_s
    ENV["TREE_FAMILY_ID"] = create(:tree_family).id.to_s

    expect {
      invoke("factory:flash",
             g1_uid, "BATCH-E2E", "A",
             operator.id.to_s, supervisor.id.to_s, "fw-e2e-1.0")
    }.to change(ProvisioningSession, :count).by(1)
       .and change(Tree, :count).by(1)

    expect(Tree.find_by!(did: "SNET-80B12004"))
      .to have_attributes(silicon_uid_hex: g1_uid, cluster_id: cluster.id)

    session = ProvisioningSession.order(:id).last
    expect(session).to have_attributes(state: "pending", device_uid: "SNET-80B12004")

    supervisor_credentials!
    invoke("factory:approve", session.id.to_s)

    # Без EXECUTE=1 — план: схвалення лишається, і та сама сесія йде вживу.
    expect {
      invoke("factory:execute", session.id.to_s)
    }.to change(HardwareKey, :count).by(1)
       .and change(AuditLog.where(action: "factory_flash"), :count).by(1)
    expect(session.reload).to have_attributes(state: "supervisor_approved", error_message: nil)

    hw_key = HardwareKey.find_by!(device_uid: "SNET-80B12004")
    expect(hw_key.aes_key_hex.length).to eq(32) # 16-byte LoRa key for Tree
    expect(hw_key.lorenz_seed_hex).to be_present

    # Firmware-equivalence — the AES key persisted MUST match a fresh
    # HKDF derivation from the same PROVISIONING_MASTER_KEY.
    expect(hw_key.aes_key_hex).to eq(HardwareKeyService.derive_lora_key("SNET-80B12004"))

    # [FW.54] AuditLog несе кремнієвий паспорт поряд з DID
    expect(AuditLog.where(action: "factory_flash").order(:id).last.metadata["silicon_uid_hex"]).to eq(g1_uid)

    with_fake_programmer { invoke("factory:execute", session.id.to_s) }
    expect(session.reload).to have_attributes(state: "completed", error_message: nil)
    expect(AuditLog.where(action: "factory_flash").order(:id).last.metadata).to include("dry_run" => false)
  end

  # Сімʼя голосу лишається на чипі, а pubkey — лише в базі: після її відкату друк станції — єдине місце,
  # звідки голос Королеви можна зареєструвати знову (06_06 §5.8). План нічого не шив, тож мовчить.
  it "живий прогін Королеви друкує pubkey її голосу, план — ні" do
    allow($stdout).to receive(:puts)
    queen = create(:gateway)
    invoke("factory:flash", queen.uid, "BATCH-Q", "A", operator.id.to_s, supervisor.id.to_s, "fw-e2e-1.0")
    session = ProvisioningSession.order(:id).last
    supervisor_credentials!
    invoke("factory:approve", session.id.to_s)

    expect { invoke("factory:execute", session.id.to_s) }.not_to output(/QATT pubkey/).to_stdout
    registered = satisfy("carry the registered pubkey") do |text|
      text[/QATT pubkey:\s+(\h{64})/, 1] == HardwareKey.find_by!(device_uid: queen.uid).ed25519_public_key_hex
    end
    with_fake_programmer { expect { invoke("factory:execute", session.id.to_s) }.to output(registered).to_stdout }
  end

  # CLI, що відповідає паспортом g1 і чистою сторінкою ключів, а на все інше каже «гаразд»; семантику судить
  # session_run_execute_path_spec, тут — лише що EXECUTE=1 доходить до живого прогону.
  def with_fake_programmer
    Dir.mktmpdir do |dir|
      exe = File.join(dir, "STM32_Programmer_CLI")
      File.write(exe, "#!/bin/sh\necho '0x1FFF7590 : 0039002F 31385115 38323634'\necho '0x0803E000 : FFFFFFFF'\n")
      File.chmod(0o755, exe)
      path = ENV["PATH"]
      begin
        ENV["PATH"]    = "#{dir}#{File::PATH_SEPARATOR}#{path}"
        ENV["EXECUTE"] = "1"
        yield
      ensure
        ENV["PATH"] = path
        ENV.delete("EXECUTE")
      end
    end
  end

  # [SEC.3] Дерево й сесія — одна транзакція: відхилена сесія не лишає дерева-привида, яке
  # вже ввійшло б у число активних (лічильник кластера, leaf0 тижневого якоря).
  it "відхилена сесія не лишає по собі дерева" do
    allow($stdout).to receive(:puts)
    cluster = create(:cluster)
    ENV["CLUSTER_ID"]     = cluster.id.to_s
    ENV["TREE_FAMILY_ID"] = create(:tree_family).id.to_s
    ENV["RDP_LEVEL"]      = "2" # L2 конвеєр не палить — сесія такого рівня не створиться

    expect {
      invoke("factory:flash", g1_uid, "BATCH-L2", "A", operator.id.to_s, supervisor.id.to_s, "fw-e2e-1.0")
    }.to raise_error(ActiveRecord::RecordInvalid)

    expect(Tree.find_by(did: "SNET-80B12004")).to be_nil
    expect(cluster.reload.active_trees_count).to eq(0)
  end

  # [SEC.3] CLUSTER_ID виставляють на всю партію, а ключі пішли б від кластера з бази: розбіжність —
  # abort до сесії, якою б формою пристрій не назвали. Королева теж тримає KEYB свого кластера.
  {
    "UID"       => -> { tree && g1_uid },
    "голий DID" => -> { tree.did },
    "Королева"  => -> { create(:gateway).uid }
  }.each do |form, identifier|
    it "CLUSTER_ID партії проти кластера з бази → abort, сесії немає (#{form})" do
      allow($stdout).to receive(:puts)
      device_uid = instance_exec(&identifier)
      ENV["CLUSTER_ID"] = create(:cluster).id.to_s

      expect {
        invoke("factory:flash", device_uid, "BATCH-12", "A", operator.id.to_s, supervisor.id.to_s, "fw-e2e-1.0")
      }.to raise_error(SystemExit).and output(/кластер у базі/).to_stderr
      expect(ProvisioningSession.count).to eq(0)
    end
  end

  # Породу дерева уточнює поле, тож env партії тут — не наказ: прогін іде, розбіжність названо.
  it "TREE_FAMILY_ID партії проти породи з бази → попередження, а сесія є" do
    allow($stdout).to receive(:puts)
    ENV["CLUSTER_ID"]     = tree.cluster_id.to_s
    ENV["TREE_FAMILY_ID"] = create(:tree_family).id.to_s

    expect {
      invoke("factory:flash", g1_uid, "BATCH-RE", "A", operator.id.to_s, supervisor.id.to_s, "fw-e2e-1.0")
    }.to change(ProvisioningSession, :count).by(1)
     .and output(/TREE_FAMILY_ID=\d+ не застосовано.*«#{Regexp.escape(tree.tree_family.name)}»/).to_stderr
  end

  it "TREE_FAMILY_ID збігся з породою в базі → rake мовчить" do
    allow($stdout).to receive(:puts)
    ENV["TREE_FAMILY_ID"] = tree.tree_family_id.to_s

    expect {
      invoke("factory:flash", g1_uid, "BATCH-RE", "A", operator.id.to_s, supervisor.id.to_s, "fw-e2e-1.0")
    }.not_to output.to_stderr
  end

  # Підказка після схвалення мусить вести до прошивки, а не до плану, який її лише друкує.
  it "після схвалення підказує команду живого прогону" do
    allow($stdout).to receive(:puts)
    invoke("factory:flash", tree.did, "BATCH-RE", "A", operator.id.to_s, supervisor.id.to_s, "fw-e2e-1.0")
    session = ProvisioningSession.order(:id).last
    supervisor_credentials!

    expect { invoke("factory:approve", session.id.to_s) }
      .to output(/Next: EXECUTE=1 rake 'factory:execute\[#{session.id}\]'/).to_stdout
  end

  it "рядок пристрою каже, у якому він кластері і в якому стані" do
    expect {
      invoke("factory:flash", tree.did, "BATCH-RE", "A", operator.id.to_s, supervisor.id.to_s, "fw-e2e-1.0")
    }.to output(/🌳 SNET-80B12004 → SNET-80B12004 · кластер «#{Regexp.escape(tree.cluster.name)}» \(##{tree.cluster_id}\) · active$/).to_stdout
  end

  it "flash по голому DID дерева БЕЗ паспорта → abort (footgun post-FW.54)" do
    allow($stdout).to receive(:puts)
    operator; supervisor
    legacy = create(:tree) # без silicon_uid_hex

    expect {
      invoke("factory:flash",
             legacy.did, "BATCH-LEGACY", "A",
             operator.id.to_s, supervisor.id.to_s, "fw-e2e-1.0")
    }.to raise_error(SystemExit)
    expect(ProvisioningSession.where(device_uid: legacy.did)).to be_empty
  end

  it "refuses to execute when supervisor has not approved" do
    allow($stdout).to receive(:puts)
    operator; supervisor; tree

    invoke("factory:flash",
           tree.did, "BATCH-NO-APPROVE", "A",
           operator.id.to_s, supervisor.id.to_s, "fw-e2e-1.0")
    session = ProvisioningSession.order(:id).last

    expect {
      invoke("factory:execute", session.id.to_s)
    }.to raise_error(FactoryFlashing::Session::PreflightError, /supervisor_approved/)

    expect(HardwareKey.where(device_uid: tree.did)).to be_empty
  end

  it "rejects approval without the supervisor's password [SEC.3]" do
    allow($stdout).to receive(:puts)
    operator; supervisor; tree
    invoke("factory:flash",
           tree.did, "BATCH-SUP", "A",
           operator.id.to_s, supervisor.id.to_s, "fw-e2e-1.0")
    session = ProvisioningSession.order(:id).last

    # wrong supervisor password → abort (SystemExit); session stays pending
    supervisor_credentials!(password: "definitely-wrong")
    expect { invoke("factory:approve", session.id.to_s) }.to raise_error(SystemExit)
    expect(session.reload.state).to eq("pending")

    # missing password → abort too
    ENV.delete("SUPERVISOR_PASSWORD")
    expect { invoke("factory:approve", session.id.to_s) }.to raise_error(SystemExit)
    expect(session.reload.state).to eq("pending")

    # right password, missing TOTP → abort: the second factor is not optional
    ENV["SUPERVISOR_PASSWORD"] = "password12345"
    ENV.delete("SUPERVISOR_OTP")
    expect { invoke("factory:approve", session.id.to_s) }.to raise_error(SystemExit)
    expect(session.reload.state).to eq("pending")
  end
end
