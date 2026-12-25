# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe TelemetryLog, type: :model do
  before do
    silence_broadcasts!(:tree_map)
  end

  # [ARCH.56] Composite partition-PK (id, created_at) авто-детектується Rails —
  # без self.primary_key = "id" record.id повертає масив [id, created_at].
  describe "primary key" do
    it "exposes a scalar id despite the composite partition PK" do
      log = create(:telemetry_log, tree: create(:tree))
      expect(log.id).to be_an(Integer)
    end
  end

  # ⚖️ [ARCH.102, 2026-12-25] Порожня колонка читається як вимір, якого вузол не робить. Сокорух повертають разом із
  # датчиком у BOM і рядком у wire-ledger (`04_01 §3`) — тим самим комітом прибирають його й звідси.
  describe "columns" do
    it "declares neither a sap flow no sensor measures nor a root of the archive that is gone" do
      expect(described_class.column_names).not_to include("sap_flow", "archive_root")
    end
  end

  describe "#relayed_via_mesh?" do
    # Стартовий TTL залежить від типу пакета (firmware DEFAULT_TTL=3 /
    # PANIC_TTL=5) — до FW.29-panic-персистенції default=5 позначав
    # «релейнутим» КОЖЕН direct normal-пакет.
    it "returns false for a direct normal packet (TTL still at 3)" do
      log = build(:telemetry_log, mesh_ttl: 3, panic: false)
      expect(log.relayed_via_mesh?).to be false
    end

    it "returns true for a relayed normal packet (TTL decremented below 3)" do
      log = build(:telemetry_log, mesh_ttl: 2, panic: false)
      expect(log.relayed_via_mesh?).to be true
    end

    it "returns false for a direct panic packet (TTL still at 5)" do
      log = build(:telemetry_log, mesh_ttl: 5, panic: true)
      expect(log.relayed_via_mesh?).to be false
    end

    it "returns true for a relayed panic packet (TTL decremented below 5)" do
      log = build(:telemetry_log, mesh_ttl: 4, panic: true)
      expect(log.relayed_via_mesh?).to be true
    end
  end

  # [SEC.20] Дзеркало fw_report.h: wire-звіт contract-стану у firmware_version_id.
  describe "firmware_report helpers" do
    it "reads a running-OTA report (semantic set, reverted clear)" do
      log = build(:telemetry_log, firmware_version_id: 0x8000 | 42)
      expect(log.firmware_report_semantic?).to be true
      expect(log.firmware_report_reverted?).to be false
      expect(log.firmware_report_contract_id).to eq(42)
    end

    it "reads a reverted report — the burned contract id stays visible" do
      log = build(:telemetry_log, firmware_version_id: 0xC000 | 42)
      expect(log.firmware_report_reverted?).to be true
      expect(log.firmware_report_contract_id).to eq(42)
    end

    it "treats a legacy C-image id as non-semantic (no contract id to read)" do
      log = build(:telemetry_log, firmware_version_id: 0x0001)
      expect(log.firmware_report_semantic?).to be false
      expect(log.firmware_report_reverted?).to be false
      expect(log.firmware_report_contract_id).to be_nil
    end

    it "stays quiet on a nil wire id (panic frames carry zeroed bytes 12..13)" do
      log = build(:telemetry_log, firmware_version_id: nil)
      expect(log.firmware_report_semantic?).to be false
      expect(log.firmware_report_reverted?).to be false
    end
  end

  # ⊕ [DOC-T.131 · W1] `.partition_pruned` знято разом з останнім викликачем (мінт-воркери).

  describe "scopes" do
    describe ".recent" do
      it "orders by created_at descending" do
        tree = create(:tree)
        old_log = create(:telemetry_log, tree: tree, created_at: 2.hours.ago)
        new_log = create(:telemetry_log, tree: tree, created_at: 1.minute.ago)

        expect(described_class.recent.first).to eq(new_log)
        expect(described_class.recent.last).to eq(old_log)
      end
    end
  end

  # ⊕ [DOC-T.131 · W1] Енум `oracle_status` (PATH 1) знято разом із колонкою.

  # =========================================================================
  # ASSOCIATIONS
  # =========================================================================
  describe "associations" do
    it "belongs to tree" do
      assoc = described_class.reflect_on_association(:tree)
      expect(assoc.macro).to eq(:belongs_to)
    end

    it "belongs to gateway (optional, via queen_uid)" do
      assoc = described_class.reflect_on_association(:gateway)
      expect(assoc.macro).to eq(:belongs_to)
      expect(assoc.options[:optional]).to be true
    end

    it "does NOT expose bio_contract_firmware (mis-join trap, E.62-патерн)" do
      # firmware_version_id зберігає wire-ідентифікатор (21B uint16 /
      # CCM 4-бітний epoch-нібл), не автоінкрементний bio_contract_firmwares.id —
      # belongs_to по цій колонці повертав би чужий запис. Guard проти
      # випадкового повернення асоціації без канонізованого мапінгу.
      expect(described_class.reflect_on_association(:bio_contract_firmware)).to be_nil
    end
  end

  # =========================================================================
  # ADDITIONAL SCOPES
  # =========================================================================
  describe ".in_timeframe" do
    it "filters logs within the given time range" do
      tree = create(:tree)
      inside = create(:telemetry_log, tree: tree, created_at: 1.hour.ago)
      outside = create(:telemetry_log, tree: tree, created_at: 3.days.ago)

      result = described_class.in_timeframe(2.hours.ago, Time.current)
      expect(result).to include(inside)
      expect(result).not_to include(outside)
    end
  end

  # =========================================================================
  # BIO_STATUS ENUM
  # =========================================================================
  describe "bio_status enum" do
    let(:tree) { create(:tree) }

    it "supports homeostasis status" do
      log = build(:telemetry_log, tree: tree, bio_status: :homeostasis)
      expect(log).to be_bio_status_homeostasis
    end

    it "supports stress status" do
      log = build(:telemetry_log, tree: tree, bio_status: :stress)
      expect(log).to be_bio_status_stress
    end

    it "supports anomaly status" do
      log = build(:telemetry_log, tree: tree, bio_status: :anomaly)
      expect(log).to be_bio_status_anomaly
    end

    it "supports vm_error status" do
      log = build(:telemetry_log, tree: tree, bio_status: :vm_error)
      expect(log).to be_bio_status_vm_error
    end
  end

  describe "no ActiveRecord validations on hot path" do
    it "does not validate presence of sensor fields" do
      log = described_class.new(tree: create(:tree), bio_status: :homeostasis)

      # Model should not have validations on sensor fields —
      # data is validated in TelemetryUnpackerService
      expect(log.errors.attribute_names).not_to include(
        :voltage_mv, :temperature_c, :acoustic_events,
        :metabolism_s, :growth_points, :mesh_ttl
      )
    end
  end

  # ⊕ [DOC-T.131 · W1] Пломбу `merkle_leaf` і її гард знято разом із колонкою (писача — зрізом W5).

  # ⚖️ [FW.66 (Б) · S8] Версія листа й сирий кадр: у корені (мінт, тижневий L1) рядок буває
  # раніше за стемп, тож пломби запізно — пару тримають attr_readonly і CHECK у базі (KENOSIS:
  # AR-валідації гарячий шлях не тримає, а CHECK бачить і `insert_all`, і сирий SQL).
  describe "leaf version ⟷ raw frame" do
    let(:tree) { create(:tree) }

    it "refuses to re-label or re-frame a row after INSERT (attr_readonly)" do
      log = create(:telemetry_log, :ccm_leaf, tree: tree)
      expect { log.update!(leaf_version: 1) }.to raise_error(ActiveRecord::ReadonlyAttributeError)
      expect { log.update!(raw_record: Random.bytes(30)) }.to raise_error(ActiveRecord::ReadonlyAttributeError)
    end

    it "the CHECK refuses v2 without a 30-byte frame and v1 with one — even past the model" do
      expect { create(:telemetry_log, tree: tree, leaf_version: 2, raw_record: nil) }
        .to raise_error(ActiveRecord::StatementInvalid, /telemetry_logs_leaf_version_shape/)
      expect { create(:telemetry_log, tree: tree, leaf_version: 1, raw_record: Random.bytes(30)) }
        .to raise_error(ActiveRecord::StatementInvalid, /telemetry_logs_leaf_version_shape/)
      expect { create(:telemetry_log, :ccm_leaf, tree: tree, raw_record: Random.bytes(29)) }
        .to raise_error(ActiveRecord::StatementInvalid, /telemetry_logs_leaf_version_shape/)
      expect { create(:telemetry_log, :ccm_leaf, tree: tree, raw_record: Random.bytes(31)) }
        .to raise_error(ActiveRecord::StatementInvalid, /telemetry_logs_leaf_version_shape/)
      expect { create(:telemetry_log, :ccm_leaf, tree: tree, leaf_version: 3) }
        .to raise_error(ActiveRecord::StatementInvalid, /telemetry_logs_leaf_version_shape/)
    end

    # ⚖️ [S8b] Вміст листа v2 понад кадр: бали — ще й база мінту, тож ні переписати, ні дробити.
    it "refuses to rewrite the envelope hash, the formula input or the points after INSERT" do
      log = create(:telemetry_log, :ccm_leaf, tree: tree)

      expect { log.update!(qatt_envelope_sha256: Random.bytes(32)) }.to raise_error(ActiveRecord::ReadonlyAttributeError)
      expect { log.update!(ema_delta_t_s: 600) }.to raise_error(ActiveRecord::ReadonlyAttributeError)
      expect { log.update!(growth_points: 62) }.to raise_error(ActiveRecord::ReadonlyAttributeError)
    end

    it "the CHECK holds v2 points whole and present, the EMA in u16 and the hash at 32 bytes" do
      [ nil, 10.5, -2 ].each do |points|
        expect { create(:telemetry_log, :ccm_leaf, tree: tree, growth_points: points) }
          .to raise_error(ActiveRecord::StatementInvalid, /telemetry_logs_leaf_version_shape/)
      end
      expect { create(:telemetry_log, :ccm_leaf, tree: tree, ema_delta_t_s: 65_536) }
        .to raise_error(ActiveRecord::StatementInvalid, /telemetry_logs_ema_delta_t_s_range/)
      expect { create(:telemetry_log, :ccm_leaf, tree: tree, qatt_envelope_sha256: Random.bytes(31)) }
        .to raise_error(ActiveRecord::StatementInvalid, /telemetry_logs_qatt_envelope_sha256_shape/)
    end

    # Висячий хеш у заякореному листі верифікатор читав би підробкою назавжди — тож його не пускає FK.
    it "the FK refuses an envelope hash that points at no stored envelope" do
      expect { create(:telemetry_log, :ccm_leaf, tree: tree, qatt_envelope_sha256: Random.bytes(32)) }
        .to raise_error(ActiveRecord::InvalidForeignKey)
    end

    it "has no schema default — a writer that forgets the version fails loudly, not as v1" do
      expect(described_class.column_defaults["leaf_version"]).to be_nil
      expect { create(:telemetry_log, tree: tree, leaf_version: nil) }
        .to raise_error(ActiveRecord::NotNullViolation)
    end
  end
end
