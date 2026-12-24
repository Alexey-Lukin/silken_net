# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe HardwareKeyService, type: :service do
  let(:tree_family) { create(:tree_family) }
  let(:cluster) { create(:cluster) }
  let(:tree) { create(:tree, cluster: cluster, tree_family: tree_family) }
  # Post-ARCH.42: Tree-shaped HardwareKey має 32 hex (16-byte AES-128 LoRa key).
  let(:original_key) { SecureRandom.hex(16).upcase }

  before do
    # Configure ActiveRecord Encryption for tests
    ActiveRecord::Encryption.configure(
      primary_key: "test-primary-key-that-is-long-enough",
      deterministic_key: "test-deterministic-key-long-enough",
      key_derivation_salt: "test-salt-value-for-derivation-ok"
    )
  end

  # [FW.17] Tree-ротація гейтована на CCM-flip; тут відкриваємо для тестів шляху.
  def open_ratchet_gate!
    allow(HardwareKeyService).to receive(:ratchet_dispatch_enabled?).and_return(true)
  end

  describe "#rotate!" do
    let!(:hardware_key) do
      HardwareKey.create!(
        device_uid: tree.did,
        aes_key_hex: original_key,
        previous_aes_key_hex: nil,
        lorenz_seed_hex: SecureRandom.hex(32).upcase
      )
    end

    it "successfully rotates the key when no previous rotation is pending" do
      open_ratchet_gate!
      service = described_class.new(tree)
      new_key = service.rotate!

      hardware_key.reload
      expect(hardware_key.aes_key_hex).to eq(new_key)
      expect(hardware_key.previous_aes_key_hex).to eq(original_key)
      expect(hardware_key.rotated_at).not_to be_nil
    end

    # [ARCH.57] Ротація → audit-ланцюг; key-матеріал у metadata НЕ потрапляє.
    it "records the rotation into the audit chain without key material" do
      create(:user, :super_admin, email_address: "oracle.executioner@system.silkennet.com",
                                  first_name: "Oracle", last_name: "Executioner")
      open_ratchet_gate!

      expect { described_class.new(tree).rotate! }
        .to change { AuditLogWorker.jobs.size }.by(1)

      job = AuditLogWorker.jobs.last
      attrs = job["args"].first
      expect(attrs["action"]).to eq("hardware_key_rotated")
      expect(attrs["metadata"]).to include("mode" => "ratchet", "device_uid" => tree.did)
      expect(attrs["metadata"].values.join).not_to include(hardware_key.reload.aes_key_hex)
    end

    # [FW.17] Tree-шлях — ратчет, не SecureRandom: новий ключ детермінований
    # (K_{v+1} = KeyRatchet), версія інкрементована.
    it "derives the Tree key via Hash-Ratchet" do
      open_ratchet_gate!
      expected = Cryptography::KeyRatchet.advance_hex(
        original_key, Cryptography::KeyRatchet.did_to_u32(tree.did), from: 0, to: 1
      )

      new_key = described_class.new(tree).rotate!

      expect(new_key).to eq(expected)
      hardware_key.reload
      expect(hardware_key.key_version).to eq(1)
    end

    # [FW.17 · 03_05 §2.5] DLFC кадру 0x9E видається тією ж транзакцією, що
    # відкриває grace, — інакше кадру не було б з чим підписати.
    it "issues the rotation's DLFC together with opening the grace" do
      open_ratchet_gate!
      hardware_key.update!(downlink_frame_counter: 41)

      described_class.new(tree).rotate!

      expect(hardware_key.reload.downlink_frame_counter).to eq(42)
      expect(Downlink::CommandFrame.rotate_key(hardware_key).bytesize).to eq(17)
    end

    # Golden-KAT (K0=000102..0F, DID=0xDEADBEEF → K1) — той самий вектор, що
    # firmware/test/test_key_ratchet.c: пінує крос-шаровий wiring did_to_u32+advance.
    it "matches the firmware golden KAT through the full service path" do
      open_ratchet_gate!
      kat_tree = create(:tree, did: "SNET-DEADBEEF", cluster: cluster, tree_family: tree_family)
      HardwareKey.create!(
        device_uid: kat_tree.did,
        aes_key_hex: "000102030405060708090A0B0C0D0E0F",
        lorenz_seed_hex: SecureRandom.hex(32).upcase
      )

      new_key = described_class.new(kat_tree).rotate!

      expect(new_key).to eq("C2A8861DEF01E2A944D3CD989A7CF117")
    end

    it "refuses Tree rotation while the FW17 gate is closed (no DB change)" do
      service = described_class.new(tree)

      expect { service.rotate! }
        .to raise_error(HardwareKeyService::RatchetGateClosedError, /FW17_RATCHET_DOWNLINK_ENABLED/)

      hardware_key.reload
      expect(hardware_key.aes_key_hex).to eq(original_key)
      expect(hardware_key.key_version).to eq(0)
    end

    it "raises error when previous rotation is still pending (dead-end protection)" do
      # Same byte-length as the active key (Tree LoRa AES-128 = 16 bytes / 32 hex)
      hardware_key.update!(previous_aes_key_hex: SecureRandom.hex(16).upcase)

      service = described_class.new(tree)
      expect {
        service.rotate!
      }.to raise_error(HardwareKeyService::RotationPendingError, /Ротація заблокована/)

      # Key should remain unchanged
      hardware_key.reload
      expect(hardware_key.aes_key_hex).to eq(original_key)
    end

    # [FW.60] Доставки 0x9E в ротації немає — заявкою є відкритий Grace:
    # `Downlink::PendingQueueService#key_rotation_payload` деривує з нього кадр на
    # кожному poll'і Королеви (друга половина доказу —
    # `spec/services/downlink/pending_queue_service_spec.rb`, «derivable з Dual-Key Grace»).
    it "arms the Grace the poll-tract derives 0x9E from" do
      open_ratchet_gate!

      described_class.new(tree).rotate!

      hardware_key.reload
      expect(hardware_key.aes_key_hex).not_to eq(original_key)
      expect(hardware_key.key_version).to eq(1)
      expect(hardware_key.previous_aes_key_hex).to eq(original_key)
    end

    it "allows rotation after grace period is cleared" do
      open_ratchet_gate!
      # First rotation
      service = described_class.new(tree)
      service.rotate!

      # Clear grace period (simulating device confirmation)
      hardware_key.reload
      hardware_key.clear_grace_period!

      # Second rotation should now succeed
      expect {
        service.rotate!
      }.not_to raise_error
    end
  end

  describe ".provision" do
    # Post-ARCH.42: Tree provision повертає 32-hex AES-128 LoRa ключ.
    it "creates a HardwareKey and returns hex key" do
      result = described_class.provision(tree)

      expect(result).to be_a(String)
      expect(result.length).to eq(32) # 16 bytes = 32 hex chars (AES-128 LoRa, post-ARCH.42)
      expect(result).to match(/\A[0-9A-F]+\z/)

      hw_key = HardwareKey.find_by(device_uid: tree.did)
      expect(hw_key).to be_present
      expect(hw_key.aes_key_hex).to eq(result)
    end

    it "uses uid for gateway devices" do
      gateway = create(:gateway, cluster: cluster)

      result = described_class.provision(gateway)

      hw_key = HardwareKey.find_by(device_uid: gateway.uid)
      expect(hw_key).to be_present
      expect(hw_key.aes_key_hex).to eq(result)
    end

    context "with PROVISIONING_MASTER_KEY (HKDF mode)" do
      before do
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("PROVISIONING_MASTER_KEY").and_return("test-master-key-for-hkdf-derive!")
      end

      it "derives deterministic key from device_uid via HKDF" do
        result1 = described_class.derive_device_key(tree.did)
        result2 = described_class.derive_device_key(tree.did)

        expect(result1).to eq(result2) # Deterministic: same UID = same key
        expect(result1.length).to eq(64)
        expect(result1).to match(/\A[0-9A-F]+\z/)
      end

      it "derives different keys for different devices" do
        gateway = create(:gateway, cluster: cluster)

        key_tree = described_class.derive_device_key(tree.did)
        key_gateway = described_class.derive_device_key(gateway.uid)

        expect(key_tree).not_to eq(key_gateway)
      end
    end

    context "without PROVISIONING_MASTER_KEY [SEC.11 hard cutover]" do
      before do
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("PROVISIONING_MASTER_KEY").and_return(nil)
      end

      it "raises SecurityError — no SecureRandom fallback" do
        expect {
          described_class.derive_device_key("DEVICE-A")
        }.to raise_error(SecurityError, /PROVISIONING_MASTER_KEY/)
      end

      it "blocks .provision (no HardwareKey created)" do
        expect {
          described_class.provision(tree)
        }.to raise_error(SecurityError, /PROVISIONING_MASTER_KEY/)

        expect(HardwareKey.find_by(device_uid: tree.did)).to be_nil
      end
    end
  end

  # [FW.2 гейт (в)] Cluster control-plane ключ (KEYB) — двоключова модель
  describe ".derive_broadcast_key" do
    before do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("PROVISIONING_MASTER_KEY").and_return("test-master-key-for-hkdf-derive!")
    end

    it "derives a deterministic 16-byte (32-hex) key per cluster" do
      k1 = described_class.derive_broadcast_key(cluster.id)
      k2 = described_class.derive_broadcast_key(cluster.id)

      expect(k1).to eq(k2)
      expect(k1.length).to eq(32) # AES-128
      expect(k1).to match(/\A[0-9A-F]+\z/)
    end

    it "isolates clusters — різні cluster_id дають різні KEYB" do
      expect(described_class.derive_broadcast_key(1)).not_to eq(described_class.derive_broadcast_key(2))
    end

    it "is domain-separated from the per-device session key on the same salt input" do
      # Навіть якби DID текстуально збігся з "cluster:<id>", info-string розводить домени
      collision_salt = "cluster:#{cluster.id}"
      session_key = described_class.derive_lora_key(collision_salt)
      expect(described_class.derive_broadcast_key(cluster.id)).not_to eq(session_key)
    end

    it "is domain-separated from the OTA seal key (same salt domain, different info)" do
      seal_seed = OtaSealKeyService.signing_key_for(cluster.id).to_bytes.unpack1("H*").upcase
      keyb      = described_class.derive_broadcast_key(cluster.id)
      expect(seal_seed).not_to start_with(keyb)
    end

    it "raises without cluster_id" do
      expect { described_class.derive_broadcast_key(nil) }.to raise_error(ArgumentError, /cluster_id/)
    end

    it "raises SecurityError without a master key [SEC.11]" do
      allow(ENV).to receive(:[]).with("PROVISIONING_MASTER_KEY").and_return(nil)
      expect {
        described_class.derive_broadcast_key(cluster.id)
      }.to raise_error(SecurityError, /PROVISIONING_MASTER_KEY/)
    end
  end

  # [FW.17] Епоха кореня (⚖️ 2026-09-28, 03_05 §3.8): e = 0 бітово дорівнює ключу до
  # присуду (наявні дерева нічого не переписують), e ≥ 1 — info з суфіксом `:e<N>`.
  describe ".derive_lora_key epoch" do
    let(:master) { "test-master-key-for-hkdf-derive!" }

    def hkdf(info)
      OpenSSL::KDF.hkdf(master, salt: "SNET-80B12004", info: info, length: 16, hash: "SHA256").unpack1("H*").upcase
    end

    it "keeps epoch 0 bit-identical to the pre-epoch key (plain info)" do
      expect(described_class.derive_lora_key("SNET-80B12004", master_key: master))
        .to eq(hkdf("silken-aes-128-lora-key"))
      expect(described_class.derive_lora_key("SNET-80B12004", epoch: 0, master_key: master))
        .to eq(hkdf("silken-aes-128-lora-key"))
    end

    it "derives epoch N from the `:e<N>` info — a root no earlier key leads to" do
      e1 = described_class.derive_lora_key("SNET-80B12004", epoch: 1, master_key: master)
      e2 = described_class.derive_lora_key("SNET-80B12004", epoch: 2, master_key: master)

      expect(e1).to eq(hkdf("silken-aes-128-lora-key:e1"))
      expect(e2).to eq(hkdf("silken-aes-128-lora-key:e2"))
      expect([ e1, e2 ]).not_to include(hkdf("silken-aes-128-lora-key"))
    end

    it "rejects a negative or non-integer epoch" do
      expect { described_class.derive_lora_key("SNET-80B12004", epoch: -1, master_key: master) }.to raise_error(ArgumentError)
      expect { described_class.derive_lora_key("SNET-80B12004", epoch: "1", master_key: master) }.to raise_error(ArgumentError)
    end
  end

  describe ".rotate" do
    let!(:hardware_key) do
      HardwareKey.create!(
        device_uid: tree.did,
        aes_key_hex: original_key,
        previous_aes_key_hex: nil,
        lorenz_seed_hex: SecureRandom.hex(32).upcase
      )
    end

    it "finds device by DID (Tree) and calls rotate!" do
      open_ratchet_gate!
      new_key = described_class.rotate(tree.did)

      expect(new_key).to be_a(String)
      # Post-ARCH.42: Tree LoRa AES-128 rotation повертає 32-hex (16 bytes).
      expect(new_key.length).to eq(32)

      hardware_key.reload
      expect(hardware_key.aes_key_hex).to eq(new_key)
      expect(hardware_key.previous_aes_key_hex).to eq(original_key)
    end

    it "finds device by UID (Gateway) and calls rotate!" do
      gateway = create(:gateway, cluster: cluster)
      gw_key_hex = SecureRandom.hex(32).upcase
      gw_hw_key = HardwareKey.create!(
        device_uid: gateway.uid,
        aes_key_hex: gw_key_hex,
        previous_aes_key_hex: nil,
        lorenz_seed_hex: SecureRandom.hex(32).upcase
      )

      new_key = described_class.rotate(gateway.uid)

      gw_hw_key.reload
      expect(gw_hw_key.aes_key_hex).to eq(new_key)
      expect(gw_hw_key.previous_aes_key_hex).to eq(gw_key_hex)
    end

    it "raises when device not found" do
      expect {
        described_class.rotate("NONEXISTENT-DID")
      }.to raise_error(RuntimeError, /не знайдено/)
    end

    # Під відкритим grace `previous_aes_key_hex` — єдиний ключ, який пристрій тримає. Порада закрити
    # його рукою стерла б цей ключ, тож відмова мусить називати те, що закриває grace насправді.
    describe "the way out it names while a rotation is pending" do
      def refusal_for(device_uid)
        described_class.rotate(device_uid)
        described_class.rotate(device_uid)
      rescue HardwareKeyService::RotationPendingError => e
        e.message
      end

      it "sends a Queen to the re-flash that delivers the rotated key" do
        gateway = create(:gateway, cluster: cluster)
        described_class.provision(gateway)

        refusal = refusal_for(gateway.uid)
        expect(refusal).to include("REFLASH_ACK=#{gateway.uid}")
        expect(refusal).not_to include("вручну")
        expect(refusal).to include("06_06 §5.8") # відкат бази міг забути прошивку, що вже була: тоді стенд зайвий
      end

      it "makes a tree wait for the first frame under the new key" do
        open_ratchet_gate!

        refusal = refusal_for(tree.did)
        expect(refusal).to include("першого кадру новим ключем")
        expect(refusal).not_to include("вручну")
      end
    end
  end

  # Ротація, сесія прошивки й ремонт епохи (06_06 §5.8) пишуть той самий рядок дерева, і кожне судить зі
  # старого стану. Транзакційна фікстура ділить одне зʼєднання на всі потоки, і чекати на чужий лок у ній
  # нікому, тож тут — два справжні; рядок ключа живе без дерева, і прибрати після себе треба лише його.
  describe "two writers of one key row" do
    self.use_transactional_tests = false

    let(:did)  { "SNET-0FACADE5" }
    let(:row)  { HardwareKey.find_by!(device_uid: did) }
    let(:next_key) { SecureRandom.hex(16).upcase }

    before do
      open_ratchet_gate!
      HardwareKey.create!(device_uid: did, aes_key_hex: original_key, lorenz_seed_hex: SecureRandom.hex(32).upcase)
    end

    after { HardwareKey.where(device_uid: did).delete_all }

    # Пише рядок з іншого зʼєднання й комітить не раніше, ніж хтось став за ним у чергу.
    def while_another_writes(attributes)
      written = Concurrent::Event.new
      other = Thread.new do
        HardwareKey.connection_pool.with_connection do |connection|
          HardwareKey.transaction do
            HardwareKey.find_by!(device_uid: did).update!(attributes)
            written.set
            waiting = "SELECT EXISTS (SELECT 1 FROM pg_stat_activity WHERE pg_backend_pid() = ANY(pg_blocking_pids(pid)))"
            500.times { connection.uncached { connection.select_value(waiting) } ? break : sleep(0.01) }
          end
        end
      end
      written.wait(5)
      yield
    ensure
      other.join
    end

    it "the rotation waits, then refuses: the chip already holds the root of a new epoch" do
      flashed = { epoch: 1, key_version: 0, aes_key_hex: next_key, previous_aes_key_hex: original_key }

      while_another_writes(flashed) do
        expect { described_class.new(Tree.new(did: did)).rotate! }.to raise_error(HardwareKeyService::RotationPendingError)
      end
      expect(row).to have_attributes(flashed)
    end

    it "the session waits, then re-provisions from the rotated row: no ratchet version survives the new epoch" do
      session = FactoryFlashing::Session.new(session: ProvisioningSession.new(device_uid: did), device: Tree.new(did: did),
                                             executor: instance_double(FactoryFlashing::Executor, dry_run?: false),
                                             master_key_source: nil)

      while_another_writes(key_version: 1, aes_key_hex: next_key, previous_aes_key_hex: original_key, downlink_frame_counter: 1) do
        HardwareKey.transaction { session.send(:ensure_hardware_key) }
      end
      expect(row).to have_attributes(epoch: 1, key_version: 0, downlink_frame_counter: 0)
    end

    it "the epoch repair waits, then refuses: the frame it goes by is older than the root on the chip", :aggregate_failures do
      flashed = { epoch: 100, key_version: 0, aes_key_hex: next_key, previous_aes_key_hex: nil }
      proven = Security::KeyEpochProbe::Finding.new(device_uid: did, epoch: 1, key_version: 0, frame_counter: 77)

      while_another_writes(flashed) do
        expect { Security::KeyEpochProbe.repair!(proven) }.to raise_error(/перепрошито/)
      end
      expect(row).to have_attributes(flashed)
    end
  end

  # =========================================================================
  # HKDF DERIVATION DETAILS
  # =========================================================================
  describe ".derive_device_key with HKDF" do
    before do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("PROVISIONING_MASTER_KEY").and_return("test-master-key-for-hkdf-derive!")
    end

    it "uses SHA256 as hash algorithm" do
      allow(OpenSSL::KDF).to receive(:hkdf).with(
        anything,
        hash_including(hash: "SHA256")
      ).and_call_original

      described_class.derive_device_key("TEST-DEVICE-001")

      expect(OpenSSL::KDF).to have_received(:hkdf).with(
        anything,
        hash_including(hash: "SHA256")
      )
    end

    it "uses HKDF_INFO constant as info parameter" do
      allow(OpenSSL::KDF).to receive(:hkdf).with(
        anything,
        hash_including(info: "silken-aes-256-device-key")
      ).and_call_original

      described_class.derive_device_key("TEST-DEVICE-002")

      expect(OpenSSL::KDF).to have_received(:hkdf).with(
        anything,
        hash_including(info: "silken-aes-256-device-key")
      )
    end

    # 🔴 [TEST.12, вісь ПРОВЕНАНСУ] Решта info-рядків доти не мали ЖОДНОГО
    # літерального піна: їхні оракули будувались із тієї самої константи, яку мали б
    # стерегти (`eq(derive_lora_key(...))`),
    # тобто приклад був тотожністю. Зміна константи на `…-v2` лишала сюїту зеленою,
    # а деривація віддавала інший ключ, ніж прошито в залізі.
    # Форму взято в сусіда вище: рядок ЛІТЕРАЛОМ, бо саме рядок є контрактом із
    # прошитим пристроєм. Дім значень — `03_05 §3`.
    it "прибиває решту HKDF-info ЛІТЕРАЛАМИ, бо контракт із залізом — сам рядок" do
      allow(OpenSSL::KDF).to receive(:hkdf).with(
        anything, hash_including(info: "silken-aes-128-lora-key")
      ).and_call_original
      allow(OpenSSL::KDF).to receive(:hkdf).with(
        anything, hash_including(info: "silken-aes-128-broadcast-key")
      ).and_call_original

      described_class.derive_lora_key("TEST-DEVICE-004")
      described_class.derive_broadcast_key(42)

      expect(OpenSSL::KDF).to have_received(:hkdf).with(
        anything, hash_including(info: "silken-aes-128-lora-key")
      )
      expect(OpenSSL::KDF).to have_received(:hkdf).with(
        anything, hash_including(info: "silken-aes-128-broadcast-key")
      )
    end

    it "returns exactly 64 hex characters (32 bytes)" do
      key = described_class.derive_device_key("TEST-DEVICE-003")
      expect(key.length).to eq(64)
      expect(key).to match(/\A[0-9A-F]+\z/)
    end

    it "uses device_uid as HKDF salt" do
      allow(OpenSSL::KDF).to receive(:hkdf).with(
        anything,
        hash_including(salt: "UNIQUE-UID-123")
      ).and_call_original

      described_class.derive_device_key("UNIQUE-UID-123")

      expect(OpenSSL::KDF).to have_received(:hkdf).with(
        anything,
        hash_including(salt: "UNIQUE-UID-123")
      )
    end
  end

  # =========================================================================
  # PROVISION CONFLICT
  # =========================================================================
  describe ".provision idempotency" do
    it "raises on duplicate provision for same device" do
      described_class.provision(tree)

      expect {
        described_class.provision(tree)
      }.to raise_error(ActiveRecord::RecordInvalid)
    end
  end

  # [FW.17] Legacy "sys/key_update" видалено: він слав КЛЮЧ ефіром (проти
  # принципу §3.8), не мав firmware-споживача і викликав ActuatorCommandWorker
  # з чужою арністю. Gateway-ротація тепер БД-only (доставка = re-provision).
  describe "key update downlink (post-FW.17)" do
    it "gateway rotation enqueues no downlink at all" do
      gateway = create(:gateway, :online, cluster: cluster, ip_address: "192.168.1.1")
      HardwareKey.create!(device_uid: gateway.uid, aes_key_hex: SecureRandom.hex(32).upcase, lorenz_seed_hex: SecureRandom.hex(32).upcase)

      new_key = nil
      expect { new_key = described_class.rotate(gateway.uid) }.not_to(change { Sidekiq::Queues["downlink"].size })

      expect(new_key).to be_present
    end
  end

  # [SEC.3 DI] Явний master_key: живить HKDF замість ENV — інакше non-ENV
  # adapter (Bitwarden/HSM) був би мертвим кодом.
  describe "master_key DI [SEC.3]" do
    let(:di_key) { "di-alive-proof-master-key-distinct" }

    it "derive_device_key honours the param (independent HKDF oracle)" do
      via_param = described_class.derive_device_key(tree.did, master_key: di_key)
      expect(via_param).not_to eq(described_class.derive_device_key(tree.did))

      oracle = OpenSSL::KDF.hkdf(
        di_key, salt: tree.did, info: described_class::COAP_HKDF_INFO,
        length: described_class::COAP_KEY_SIZE_BYTES, hash: "SHA256"
      ).unpack1("H*").upcase
      expect(via_param).to eq(oracle)
    end

    it "provision threads the param into both the AES key and Lorenz K_seed" do
      described_class.provision(tree, master_key: di_key)
      row = HardwareKey.find_by!(device_uid: tree.did)

      expect(row.aes_key_hex).to eq(described_class.derive_lora_key(tree.did, master_key: di_key))
      expect(row.aes_key_hex).not_to eq(described_class.derive_lora_key(tree.did))
      expect(row.lorenz_seed_hex).to eq(SilkenNet::SeedDerivation.derive_seed(tree.did, master_key: di_key))
      expect(row.lorenz_seed_hex).not_to eq(SilkenNet::SeedDerivation.derive_seed(tree.did))
    end
  end
end
