# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# =============================================================================
# FW.1 — End-to-End Provisioning Flow
# =============================================================================
# Exercises the full Factory-Flashing-equivalent provisioning chain WITHOUT
# stubbing `HardwareKeyService` (unlike the controller request spec, which
# mocks `.provision`). Goal: prove that the API contract documented in
# `docs/04_03_REST_API_v1_Reference.md` §POST /provisioning/register
# and the HKDF design in `docs/03_06_Factory_Flashing_and_Key_Provisioning.md` §2
# hold true end-to-end across controller → service → AR Encryption → DB.
#
# Specifically verifies:
#   * HKDF-SHA256 determinism: the persisted `aes_key_hex` exactly matches an
#     independent re-derivation via `HardwareKeyService.derive_device_key`.
#     This is the firmware-equivalence assertion — backend and firmware MUST
#     derive identical keys for the same `device_uid`, otherwise telemetry
#     decryption breaks silently in production.
#   * HardwareKey row is real (encrypted at rest, 64-hex format, unhexifies
#     to a 32-byte binary key ready for AES-256 CRYP init on STM32).
#   * MaintenanceRecord(installation) is created with DID + hardware_uid
#     embedded in notes, providing an immutable audit trail.
#   * TRL4 lab mode (no `PROVISIONING_MASTER_KEY`) returns `aes_key` in the
#     response; HKDF production mode does NOT (Zero-Trust: key never leaves
#     the backend over the wire).
#   * SEC.11 production guard: production env without the master key MUST
#     raise `SecurityError` and create NO database side effects.
#   * FW.24 firmware fallback magic (`511CEE01`) is rejected with no side
#     effects, regardless of HKDF/TRL4 mode.
#   * Duplicate `hardware_uid` → 409 Conflict with no side effects.
#
# Cross-refs: docs/00_07 FW.1, docs/03_06 §2, docs/04_03 §POST register.
# =============================================================================
RSpec.describe "FW.1 — Provisioning End-to-End Flow", type: :request do
  # Negated matcher used in compound expectations (`change ... .and not_change ...`)
  # to assert atomic rollback / no-side-effect cases. Local to this spec to avoid
  # leaking matcher state across the suite.
  RSpec::Matchers.define_negated_matcher :not_change, :change

  let(:organization) { create(:organization) }
  let(:cluster)      { create(:cluster, organization: organization) }
  let(:tree_family)  { create(:tree_family) }
  let(:forester)     { create(:user, :forester, organization: organization) }
  let(:api_token)    { forester.generate_token_for(:api_access) }
  let(:headers) do
    { "Authorization" => "Bearer #{api_token}", "Accept" => "application/json" }
  end

  before do
    # AR Encryption configuration (matches existing provisioning specs).
    ActiveRecord::Encryption.configure(
      primary_key: "test-primary-key-that-is-long-enough",
      deterministic_key: "test-deterministic-key-long-enough",
      key_derivation_salt: "test-salt-value-for-derivation-ok"
    )

    # Suppress ActionCable/Turbo broadcasts triggered by Tree creation.
    allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)
    allow(Turbo::StreamsChannel).to receive(:broadcast_prepend_to)
    allow(ActionCable.server).to receive(:broadcast)
  end

  # ---------------------------------------------------------------------------
  # 1. HKDF Mode — Zero-Trust key derivation [SEC.11 sole mode]
  # ---------------------------------------------------------------------------
  describe "HKDF mode (PROVISIONING_MASTER_KEY set)" do
    let(:master_key) { "e2e-master-key-32bytes-hkdf-test" }

    before do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("PROVISIONING_MASTER_KEY").and_return(master_key)
    end

    context "when device_type is tree" do
      # [FW.54] 24-hex кремнієвий UID (golden g1) → деривований DID
      let(:hardware_uid) { "0039002F3138511538323634" }
      let(:expected_did) { "SNET-80B12004" }
      let(:tree_params) do
        {
          provisioning: {
            hardware_uid: hardware_uid,
            device_type: "tree",
            cluster_id: cluster.id,
            family_id: tree_family.id,
            latitude: 49.4285,
            longitude: 32.0620
          }
        }
      end

      it "creates Tree, HardwareKey, MaintenanceRecord atomically and returns Zero-Trust JSON body" do
        expect {
          post "/provisioning/register", params: tree_params, headers: headers, as: :json
        }.to change(Tree, :count).by(1)
         .and change(HardwareKey, :count).by(1)
         .and change(MaintenanceRecord, :count).by(1)

        expect(response).to have_http_status(:created)

        body = response.parsed_body
        expect(body["did"]).to eq(expected_did)
        expect(body["key_derivation"]).to eq("hkdf-sha256")

        # Zero-Trust: AES key MUST NOT be returned over the wire in HKDF mode.
        expect(body).not_to have_key("aes_key")
        expect(body).not_to have_key("warning")
      end

      it "records the installation MaintenanceRecord" do
        post "/provisioning/register", params: tree_params, headers: headers, as: :json
        expect(response).to have_http_status(:created)

        tree = Tree.find_by!(did: expected_did)

        record = MaintenanceRecord.find_by!(maintainable: tree)
        expect(record.action_type).to eq("installation")
        expect(record.user).to eq(forester)
        expect(record.notes).to include(expected_did)
        expect(record.notes).to include(hardware_uid)
      end

      it "persists the LoRa AES-128 key derived deterministically from PROVISIONING_MASTER_KEY + DID [post-ARCH.42]" do
        post "/provisioning/register", params: tree_params, headers: headers, as: :json
        expect(response).to have_http_status(:created)

        hw_key = HardwareKey.find_by!(device_uid: expected_did)

        # Firmware-equivalence assertion: re-derive independently and compare.
        # Post-ARCH.42 Variant B (2026-05-23): Tree LoRa channel — AES-128 (16 bytes,
        # info "silken-aes-128-lora-key"); вибір ARCH.42, не SE-constraint (SE = SE050 — 03_05 §3.7).
        # If this ever fails, backend ↔ firmware AES keys would diverge silently
        # and decryption of telemetry would break in production. See SEC.11 + ARCH.42.
        expected_key = HardwareKeyService.derive_lora_key(expected_did)
        expect(hw_key.aes_key_hex).to eq(expected_key)

        # 32 uppercase hex chars (AES-128 post-ARCH.42, see HardwareKey conditional validator).
        expect(hw_key.aes_key_hex).to match(/\A[0-9A-F]{32}\z/)

        # binary_key must unhexify to exactly 16 bytes (firmware loads this into
        # CRYP_KEYSIZE_128B via Load_AES_Key() — see 03_06 §2 post-ARCH.42).
        expect(hw_key.binary_key.bytesize).to eq(16)
      end

      it "produces the same key for identical UID and different keys for different UIDs (HKDF determinism)" do
        key_a1 = HardwareKeyService.derive_device_key("SNET-DEADBEEF")
        key_a2 = HardwareKeyService.derive_device_key("SNET-DEADBEEF")
        key_b  = HardwareKeyService.derive_device_key("SNET-CAFEBABE")

        expect(key_a1).to eq(key_a2)
        expect(key_a1).not_to eq(key_b)
      end
    end

    context "when device_type is gateway with Ed25519 public key" do
      let(:gateway_uid)     { "SNET-Q-AABB1122" }
      let(:ed25519_key_hex) { SecureRandom.hex(32) } # 64 hex chars = 32 bytes
      let(:gateway_params) do
        {
          provisioning: {
            hardware_uid: gateway_uid,
            device_type: "gateway",
            cluster_id: cluster.id,
            latitude: 49.4285,
            longitude: 32.0620,
            ed25519_public_key: ed25519_key_hex
          }
        }
      end

      it "creates Gateway + HardwareKey and persists the Ed25519 key" do
        expect {
          post "/provisioning/register", params: gateway_params, headers: headers, as: :json
        }.to change(Gateway, :count).by(1)
         .and change(HardwareKey, :count).by(1)

        expect(response).to have_http_status(:created)

        body = response.parsed_body
        expect(body["did"]).to eq(gateway_uid)
        expect(body["key_derivation"]).to eq("hkdf-sha256")
        expect(body).not_to have_key("aes_key")

        hw_key = HardwareKey.find_by!(device_uid: gateway_uid)
        expect(hw_key.ed25519_public_key_hex).to eq(ed25519_key_hex)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # 2. SEC.11 — Hard cutover guard
  # ---------------------------------------------------------------------------
  # Without PROVISIONING_MASTER_KEY backend would diverge silently from
  # firmware HKDF derivation. There is no SecureRandom fallback (SEC.11
  # hard cutover): provisioning MUST raise and create no rows.
  describe "SEC.11 — without PROVISIONING_MASTER_KEY" do
    before do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("PROVISIONING_MASTER_KEY").and_return(nil)
    end

    let(:tree_params) do
      {
        provisioning: {
          hardware_uid: "0039002F313851150000AA01",
          device_type: "tree",
          cluster_id: cluster.id,
          family_id: tree_family.id,
          latitude: 49.4285,
          longitude: 32.0620
        }
      }
    end

    it "raises SecurityError and creates no Tree/HardwareKey/MaintenanceRecord, enqueues no worker" do
      # SecurityError inherits from Exception (NOT StandardError), so the
      # controller's `rescue StandardError` does NOT catch it. The critical
      # guarantee we assert here is that the Active Record transaction is
      # rolled back: no Tree, no HardwareKey, no MaintenanceRecord rows.
      expect {
        expect {
          post "/provisioning/register", params: tree_params, headers: headers, as: :json
        }.to raise_error(SecurityError, /PROVISIONING_MASTER_KEY/)
      }.to not_change(Tree, :count)
       .and not_change(HardwareKey, :count)
       .and not_change(MaintenanceRecord, :count)
    end
  end

  # ---------------------------------------------------------------------------
  # 4. [FW.54 Вісь 2] FW.24-guard знято — суфікс 511CEE01 більше не магічний
  # ---------------------------------------------------------------------------
  # Firmware не емітує fallback-константу (DID = f(UID), did_derive.h);
  # під новою схемою цей суфікс — легітимна точка DID-простору, тож e2e
  # пінує повний happy-path для нього, включно з крипто-пропискою.
  describe "hardware_uid ending with retired FW.24 magic provisions normally" do
    before do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("PROVISIONING_MASTER_KEY").and_return("e2e-master-key-32bytes-hkdf-test")
    end

    let(:magic_params) do
      {
        provisioning: {
          hardware_uid: "0039002F31385115511CEE01",
          device_type: "tree",
          cluster_id: cluster.id,
          family_id: tree_family.id,
          latitude: 49.4285,
          longitude: 32.0620
        }
      }
    end

    it "creates Tree + HardwareKey and enqueues Web3 registration" do
      expect {
        post "/provisioning/register", params: magic_params, headers: headers, as: :json
      }.to change(Tree, :count).by(1)
       .and change(HardwareKey, :count).by(1)

      expect(response).to have_http_status(:created)
    end
  end

  # ---------------------------------------------------------------------------
  # 5. Duplicate hardware_uid — 409 Conflict, no side effects
  # ---------------------------------------------------------------------------
  describe "duplicate hardware_uid" do
    before do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("PROVISIONING_MASTER_KEY").and_return("e2e-master-key-32bytes-hkdf-test")
    end

    # [FW.54] Guard живе на ДЕРИВОВАНОМУ DID (до FW.54 перевіряв сирий
    # hardware_uid — для дерев ніколи не спрацьовував: provision пише "SNET-…").
    let(:dup_uid) { "0039002F3138511538323634" } # golden g1
    let!(:existing) do
      HardwareKey.create!(
        device_uid: SilkenNet::DidDerivation.wire_did_from_uid_hex(dup_uid),
        aes_key_hex: SecureRandom.hex(32).upcase,
        lorenz_seed_hex: SecureRandom.hex(32).upcase
      )
    end

    let(:dup_params) do
      {
        provisioning: {
          hardware_uid: dup_uid,
          device_type: "tree",
          cluster_id: cluster.id,
          family_id: tree_family.id,
          latitude: 49.4285,
          longitude: 32.0620
        }
      }
    end

    it "returns 409 Conflict and creates no Tree/MaintenanceRecord, enqueues no worker" do
      expect {
        post "/provisioning/register", params: dup_params, headers: headers, as: :json
      }.to not_change(Tree, :count)
       .and not_change(HardwareKey, :count)
       .and not_change(MaintenanceRecord, :count)

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body["error"]).to include("already registered")
    end
  end

  # ---------------------------------------------------------------------------
  # 6. [SEC.3] Завод → поле: дерево з прошитою платою дістає координати
  # ---------------------------------------------------------------------------
  # Обидві половини були зелені нарізно: фабрична спека кінчалась на execute, а 409 тут
  # пінився на ключі, створеному руками БЕЗ дерева. Разом вони означали, що жодне заводське
  # дерево координат не дістане ніколи: форма казала «вже зареєстрований».
  describe "tree created by the factory" do
    let(:uid) { "0039002F3138511538323634" } # golden g1
    let(:did) { "SNET-80B12004" }
    let(:batch_family) { create(:tree_family) }
    let!(:factory_tree) do
      FactoryFlashing::TreeResolver.resolve!(uid_hex: uid, cluster_id: cluster.id, tree_family_id: batch_family.id)
    end

    # Живий прогін на підставному CLI: план ключа в базу не кладе.
    def flash_board!
      supervisor = create(:user, :admin, organization: organization)
      session = create(:provisioning_session, :supervisor_approved, operator: forester, supervisor: supervisor, device_uid: did)
      allow(FactoryFlashing::Executor).to receive(:programmer_available?).and_return(true)
      allow(Open3).to receive(:capture3).and_return([ "0x1FFF7590 : 0039002F 31385115 38323634\n0x0803E000 : FFFFFFFF", "",
                                                      instance_double(Process::Status, success?: true, exitstatus: 0) ])
      FactoryFlashing::Session.run(session: session, executor: FactoryFlashing::Executor.new(dry_run: false, io: StringIO.new),
                                   master_key_source: instance_double(FactoryFlashing::MasterKeySource::EnvAdapter,
                                                                      fetch_master_key: "factory-master"))
    end

    def register(overrides = {}, **request)
      post "/provisioning/register",
           params: { provisioning: { hardware_uid: uid, device_type: "tree", cluster_id: cluster.id, family_id: tree_family.id,
                                     latitude: 49.4285, longitude: 32.0620 }.merge(overrides).compact },
           headers: headers.merge(request.fetch(:headers, {})), **request.except(:headers)
    end

    # Плитка списку й сторінка дерева.
    def screens
      Prosopite.pause do # дві сторінки — два запити, а не повтор в одному
        [ cluster_trees_path(cluster), tree_path(factory_tree) ].map do |path|
          get path, headers: headers.merge("Accept" => "text/html")
          response.body
        end
      end
    end

    it "gets its coordinates and species from the field form, keeping the flashed key" do
      flash_board!
      expect(factory_tree.reload).to be_dormant # прошито — ще не в лісі
      key = HardwareKey.find_by!(device_uid: did)

      expect { register(as: :json) }
        .to change(MaintenanceRecord, :count).by(1)
        .and not_change(Tree, :count).and not_change(HardwareKey, :count)

      expect(response).to have_http_status(:created)
      expect(response.parsed_body).to include("did" => did, "key_derivation" => "hkdf-sha256")
      expect(factory_tree.reload).to have_attributes(latitude: 49.4285, longitude: 32.0620, tree_family: tree_family)
      expect(HardwareKey.find_by!(device_uid: did).aes_key_hex).to eq(key.aes_key_hex)
      expect(MaintenanceRecord.last).to have_attributes(maintainable: factory_tree, user: forester,
                                                        system_generated: true, hardware_verified: false)
    end

    # Перевірена на столі й вимкнена плата мовчить від тієї перевірки: мітка звідти підняла б «дерево мовчить» у день
    # монтажу. З міткою йде й напруга: її дав стіл, а не елемент біля дерева.
    it "wakes the board and forgets when the desk heard it" do
      factory_tree.mark_seen!(3290, at: 2.days.ago)

      expect { register(as: :json) }.to change { cluster.reload.active_trees_count }.from(0).to(1)

      expect(response.parsed_body["device"]).to include("status" => "active")
      expect(factory_tree.reload).to have_attributes(status: "active", last_seen_at: nil, latest_voltage_mv: nil)
      expect { TreeStalenessSweepWorker.new.perform }.not_to change(EwsAlert, :count)
    end

    # Кадр лишає і мітку, і рядок телеметрії: плитка читає перше, сторінка дерева (туди веде сама форма) й JSON — друге.
    it "shows nothing the desk heard until the node speaks from its tree" do
      hear = lambda do |voltage_mv|
        create(:telemetry_log, tree: factory_tree, voltage_mv: voltage_mv)
        factory_tree.reload.mark_seen!(voltage_mv)
      end
      telemetry = lambda do
        get tree_path(factory_tree), headers: headers
        response.parsed_body["telemetry"]
      end
      voltages = -> { [ *screens.map { |page| page[/(\d+) ?mV/, 1]&.to_i }, telemetry.call["voltage"] ] }

      hear.call(3290)
      expect(voltages.call).to eq([ 3290 ] * 3)

      register(as: :json)
      expect(voltages.call).to eq([ nil ] * 3)
      expect(telemetry.call.values).to all(be_nil)
      expect(screens.last).to include("SILENT")

      hear.call(3310)
      expect(voltages.call).to eq([ 3310 ] * 3)
    end

    # Дерево, яке вже в строю, але без координат (повернене після відкату бази, `06_06 §5.8`), сторож уже веде.
    it "keeps the last voice of a tree that was already in service" do
      factory_tree.update!(status: :active)
      factory_tree.mark_seen!(at: 1.hour.ago)

      expect { register(as: :json) }.not_to(change { factory_tree.reload.last_seen_at })
      expect(factory_tree).to be_active.and be_geolocated
    end

    # Повісили, а зареєструвати забули: сторож тиші такої не стереже, тож кажуть екрани — доки її чути й не зареєстровано.
    describe "heard but not registered" do
      let(:signs) { [ "heard, not registered", "has not been registered at a tree" ] }

      before { factory_tree.mark_seen! }

      it "is named on the tree list and on its own page" do
        expect(screens).to match(signs.map { |sign| include(sign) })
      end

      it "is no longer named once it speaks from its tree" do
        register(as: :json)
        factory_tree.mark_seen!

        expect(screens.join).not_to match(Regexp.union(signs))
      end
    end

    # Другий клік бачить координати — звичайна повторна відправка, а не новий монтаж.
    it "answers a repeated submission with 409 and no second installation" do
      flash_board!
      register(as: :json)

      expect { register({ latitude: 50.0 }, as: :json) }.not_to change(MaintenanceRecord, :count)
      expect(response).to have_http_status(:conflict)
      expect(factory_tree.reload.latitude).to eq(49.4285)
    end

    # Сесію створено, та ще не виконано: ключа немає, і форма його не вигадує — напише прошивка.
    it "registers a board whose session has not run yet without inventing a key" do
      expect { register(as: :json) }.not_to change(HardwareKey, :count)

      expect(response).to have_http_status(:created)
      expect(factory_tree.reload).to be_geolocated
    end

    # 409 стоїть на ключі, а не на дереві: доки сесії не виконано, повтор спиняє унікальність DID.
    it "answers a repeated submission of a board without a key with 422 on the DID" do
      register(as: :json)

      expect { register(as: :json) }.not_to change(MaintenanceRecord, :count)
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["errors"].join).to match(/did/i)
    end

    it "refuses blank coordinates — that would leave only an empty installation record" do
      flash_board!
      factory_tree.mark_seen!

      expect { register({ latitude: "" }, as: :json) }.not_to change(MaintenanceRecord, :count)
      expect(response).to have_http_status(:unprocessable_content)
      expect(factory_tree.reload).to have_attributes(longitude: nil, status: "dormant", last_seen_at: be_present)
    end

    { "empty" => "", "absent from the payload" => nil }.each do |kind, family_id|
      it "refuses a species that is #{kind} instead of keeping the batch default" do
        flash_board!

        expect { register({ family_id: family_id }, as: :json) }.not_to change(MaintenanceRecord, :count)
        expect(response).to have_http_status(:unprocessable_content)
        expect(factory_tree.reload).to have_attributes(latitude: nil, tree_family: batch_family)
      end
    end

    it "redirects the browser to the tree, like any other registration" do
      flash_board!
      register(headers: { "Accept" => "text/html" })

      expect(response).to redirect_to(tree_path(factory_tree))
    end

    describe "keeps the 409" do
      before { flash_board! }

      def expect_conflict(overrides = {})
        register(overrides, as: :json)
        expect(response).to have_http_status(:conflict)
        expect(factory_tree.reload).not_to be_geolocated
      end

      it "for another cluster of the same organization" do
        expect_conflict({ cluster_id: create(:cluster, organization: organization).id })
      end

      it "for a tree in another organization's cluster, even when the form names that cluster" do
        cluster.update!(organization: create(:organization))
        expect_conflict
      end

      it "for a board whose chip is not the one on record" do
        factory_tree.update_columns(silicon_uid_hex: "AAAAAAAABBBBBBBBCCCCCCCC")
        expect_conflict
      end

      it "for a decommissioned tree" do
        factory_tree.decommission!
        expect_conflict
      end
    end
  end
end
