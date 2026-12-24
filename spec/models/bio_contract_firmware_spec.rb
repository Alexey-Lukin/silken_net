# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe BioContractFirmware, type: :model do
  # =========================================================================
  # VALIDATIONS
  # =========================================================================
  describe "validations" do
    it "is valid with factory defaults" do
      expect(build(:bio_contract_firmware)).to be_valid
    end

    describe "bytecode_payload format" do
      it "accepts valid even-length HEX payload" do
        firmware = described_class.new(version: "1.0.0", bytecode_payload: "AABBCC")
        firmware.valid?

        expect(firmware.errors[:bytecode_payload]).to be_empty
      end

      it "rejects odd-length HEX payload" do
        firmware = described_class.new(version: "1.0.1", bytecode_payload: "ABC")
        firmware.valid?

        expect(firmware.errors[:bytecode_payload]).to be_present
      end

      it "rejects single character HEX payload" do
        firmware = described_class.new(version: "1.0.2", bytecode_payload: "A")
        firmware.valid?

        expect(firmware.errors[:bytecode_payload]).to be_present
      end

      it "accepts two-character HEX payload (one byte)" do
        firmware = described_class.new(version: "1.0.3", bytecode_payload: "FF")
        firmware.valid?

        expect(firmware.errors[:bytecode_payload]).to be_empty
      end
    end

    # 🔴 Вираз із групою під повтором тримає стан КОЖНОЇ пари символів: виміряно, 8 МБ hex — близько гігабайта піку
    # проти нуля в пошуку одного зайвого символу. Пік зсередини спеки не зміряти, тож пін — на саму форму перевірки.
    describe "the HEX check" do
      it "carries no regular expression that walks the payload pair by pair" do
        regexps = described_class.validators_on(:bytecode_payload).filter_map { |validator| validator.options[:with] }

        expect(regexps).to be_empty
      end

      it "still refuses anything but whole bytes, wherever the stranger stands" do
        verdicts = [ "ZZBB", "AABZ", "AABB\n", "AA BB", "0x12", "ABC" ].map do |payload|
          build(:bio_contract_firmware, bytecode_payload: payload).tap(&:valid?).errors[:bytecode_payload]
        end

        expect(verdicts).to all(contain_exactly(a_string_including("even-length HEX")))
        expect(build(:bio_contract_firmware, bytecode_payload: "aAbB09fF")).to be_valid
      end

      it "leaves an empty payload to the presence rule alone" do
        errors = build(:bio_contract_firmware, bytecode_payload: "").tap(&:valid?).errors

        expect(errors[:bytecode_payload]).to eq([ I18n.t("errors.messages.blank") ])
      end
    end

    describe "bytecode_payload size limit" do
      it "rejects payload exceeding 512 KB (256 KB binary)" do
        oversized = build(:bio_contract_firmware, bytecode_payload: "AA" * (256.kilobytes + 1))
        expect(oversized).not_to be_valid
        expect(oversized.errors[:bytecode_payload]).to be_present
      end

      it "accepts payload at exactly 512 KB" do
        exact = build(:bio_contract_firmware, bytecode_payload: "AA" * 256.kilobytes)
        expect(exact).to be_valid
      end
    end

    describe "target_hardware_type" do
      it "accepts 'Tree' as valid hardware type" do
        firmware = build(:bio_contract_firmware, target_hardware_type: "Tree")
        expect(firmware).to be_valid
      end

      it "accepts 'Gateway' as valid hardware type" do
        firmware = build(:bio_contract_firmware, target_hardware_type: "Gateway")
        expect(firmware).to be_valid
      end

      it "accepts nil (universal firmware)" do
        firmware = build(:bio_contract_firmware, target_hardware_type: nil)
        expect(firmware).to be_valid
      end

      it "rejects invalid hardware type" do
        firmware = build(:bio_contract_firmware, target_hardware_type: "Drone")
        expect(firmware).not_to be_valid
        expect(firmware.errors[:target_hardware_type]).to be_present
      end
    end

    describe "rollout_percentage" do
      it "accepts valid percentage (1-100)" do
        firmware = build(:bio_contract_firmware, rollout_percentage: 50)
        expect(firmware).to be_valid
      end

      it "accepts 0 as valid percentage" do
        firmware = build(:bio_contract_firmware, rollout_percentage: 0)
        expect(firmware).to be_valid
      end

      it "rejects negative percentage" do
        firmware = build(:bio_contract_firmware, rollout_percentage: -1)
        expect(firmware).not_to be_valid
      end

      it "rejects percentage over 100" do
        firmware = build(:bio_contract_firmware, rollout_percentage: 101)
        expect(firmware).not_to be_valid
      end
    end

    # =========================================================================
    # COMPATIBLE HARDWARE VERSIONS (Hardware Compatibility Matrix)
    # =========================================================================
    describe "compatible_hardware_versions" do
      it "defaults to empty array" do
        firmware = build(:bio_contract_firmware)
        expect(firmware.compatible_hardware_versions).to eq([])
      end

      it "accepts valid hardware version strings" do
        firmware = build(:bio_contract_firmware, compatible_hardware_versions: %w[v1.0 v2.0-STM32H7])
        expect(firmware).to be_valid
      end

      it "accepts empty array (universal firmware)" do
        firmware = build(:bio_contract_firmware, compatible_hardware_versions: [])
        expect(firmware).to be_valid
      end

      it "rejects non-array value" do
        firmware = build(:bio_contract_firmware)
        firmware.compatible_hardware_versions = "v1.0"
        expect(firmware).not_to be_valid
        expect(firmware.errors[:compatible_hardware_versions]).to be_present
      end

      it "rejects array with empty strings" do
        firmware = build(:bio_contract_firmware, compatible_hardware_versions: [ "v1.0", "" ])
        expect(firmware).not_to be_valid
        expect(firmware.errors[:compatible_hardware_versions]).to be_present
      end

      it "rejects array with non-string elements" do
        firmware = build(:bio_contract_firmware, compatible_hardware_versions: [ "v1.0", 42 ])
        expect(firmware).not_to be_valid
        expect(firmware.errors[:compatible_hardware_versions]).to be_present
      end

      it "rejects array with nil elements" do
        firmware = build(:bio_contract_firmware, compatible_hardware_versions: [ "v1.0", nil ])
        expect(firmware).not_to be_valid
        expect(firmware.errors[:compatible_hardware_versions]).to be_present
      end

      it "works with :with_hardware_versions factory trait" do
        firmware = build(:bio_contract_firmware, :with_hardware_versions)
        expect(firmware).to be_valid
        expect(firmware.compatible_hardware_versions).to eq(%w[v1.0 v1.1 v2.0])
      end
    end
  end

  # =========================================================================
  # ASSOCIATIONS
  # =========================================================================
  describe "associations" do
    it "optionally belongs to a tree_family" do
      family = create(:tree_family)
      firmware = create(:bio_contract_firmware, tree_family: family)
      expect(firmware.tree_family).to eq(family)
    end

    it "is valid without a tree_family" do
      firmware = build(:bio_contract_firmware, tree_family: nil)
      expect(firmware).to be_valid
    end
  end

  # =========================================================================
  # CALLBACKS (SHA-256)
  # =========================================================================
  describe "#compute_binary_sha256 (before_save)" do
    it "computes SHA-256 when payload is set" do
      firmware = create(:bio_contract_firmware, bytecode_payload: "AABBCCDD")
      binary = [ "AABBCCDD" ].pack("H*")
      expected = Digest::SHA256.hexdigest(binary)
      expect(firmware.binary_sha256).to eq(expected)
    end

    it "updates SHA-256 when payload changes" do
      firmware = create(:bio_contract_firmware, bytecode_payload: "AABB")
      firmware.update!(bytecode_payload: "CCDD")
      binary = [ "CCDD" ].pack("H*")
      expect(firmware.binary_sha256).to eq(Digest::SHA256.hexdigest(binary))
    end

    it "resets memoized binary_payload when bytecode_payload changes" do
      firmware = create(:bio_contract_firmware, bytecode_payload: "AABB")
      # Trigger memoization of old binary_payload
      _old_binary = firmware.binary_payload

      firmware.update!(bytecode_payload: "CCDD")

      # binary_payload should now reflect the NEW bytecode, not cached old value
      expect(firmware.binary_payload).to eq([ "CCDD" ].pack("H*"))
      expect(firmware.verify_integrity!).to be true
    end

    it "does not recompute SHA-256 when other attributes change" do
      firmware = create(:bio_contract_firmware)
      original_sha = firmware.binary_sha256

      firmware.update!(version: "99.9.9")

      expect(firmware.binary_sha256).to eq(original_sha)
    end
  end

  # =========================================================================
  # INTEGRITY VERIFICATION
  # =========================================================================
  describe "#verify_integrity!" do
    it "returns true when SHA-256 matches" do
      firmware = create(:bio_contract_firmware, bytecode_payload: "AABBCCDD")
      expect(firmware.verify_integrity!).to be true
    end

    it "raises IntegrityError when SHA-256 does not match" do
      firmware = create(:bio_contract_firmware, bytecode_payload: "AABBCCDD")
      firmware.update_column(:binary_sha256, "corrupted_hash_value")

      expect { firmware.verify_integrity! }.to raise_error(BioContractFirmware::IntegrityError, /SHA-256 mismatch/)
    end
  end

  # =========================================================================
  # DEPLOY GLOBALLY (Phased Rollout)
  # =========================================================================
  describe "#deploy_globally!" do
    it "sets is_active to true and records rollout_percentage" do
      firmware = create(:bio_contract_firmware)
      firmware.deploy_globally!(percentage: 5)
      firmware.reload

      expect(firmware.is_active).to be true
      expect(firmware.rollout_percentage).to eq(5)
    end

    it "defaults to 100% when percentage not specified" do
      firmware = create(:bio_contract_firmware)
      firmware.deploy_globally!
      firmware.reload

      expect(firmware.rollout_percentage).to eq(100)
    end

    it "clamps percentage to minimum 1" do
      firmware = create(:bio_contract_firmware)
      firmware.deploy_globally!(percentage: 0)
      firmware.reload

      expect(firmware.rollout_percentage).to eq(1)
    end

    # 🔴 [ARCH.85] Кенозис мусить накривати й БЕЗТИПНИХ предків: `where(type: X)`
    # це SQL `= 'X'`, а NULL не дорівнює нічому — тож до фіксу рядки без типу
    # не гасились НІКОЛИ. Писальників колонки не було взагалі, отже безтипні —
    # це всі наявні рядки, і перший типізований реліз лишав би їх активними.
    #
    # ⚠️ Пін іде ТРІЙКОЮ, бо кожен елемент доводить своє: безтипний предок
    # гаситься (нова поведінка) · ЧУЖИЙ тип виживає (стара межа не зламана) ·
    # свій тип гаситься (базовий контракт). Без другого елемента фікс міг би
    # виявитись «гасить усе підряд», і приклад цього не побачив би.
    it "гасить безтипних предків, не зачіпаючи ЧУЖИЙ тип" do
      untyped   = create(:bio_contract_firmware, target_hardware_type: nil, is_active: true)
      other_hw  = create(:bio_contract_firmware, target_hardware_type: "Gateway", is_active: true)
      same_hw   = create(:bio_contract_firmware, target_hardware_type: "Tree", is_active: true)
      release   = create(:bio_contract_firmware, target_hardware_type: "Tree")

      release.deploy_globally!

      expect(untyped.reload.is_active).to be(false), "безтипний предок лишився активним зомбі"
      expect(same_hw.reload.is_active).to be(false), "предок свого типу не згашений"
      expect(other_hw.reload.is_active).to be(true), "чужий тип згашено — межа зламана"
    end

    # Дзеркало: безтипний реліз лишається legacy-поведінкою й типізованих не
    # чіпає — інакше фікс тихо ввів би нову семантику для старого шляху.
    it "безтипний реліз не гасить типізованих" do
      typed   = create(:bio_contract_firmware, target_hardware_type: "Tree", is_active: true)
      release = create(:bio_contract_firmware, target_hardware_type: nil)

      release.deploy_globally!

      expect(typed.reload.is_active).to be(true)
    end

    it "clamps percentage to maximum 100" do
      firmware = create(:bio_contract_firmware)
      firmware.deploy_globally!(percentage: 200)
      firmware.reload

      expect(firmware.rollout_percentage).to eq(100)
    end

    it "deactivates other active firmwares" do
      old = create(:bio_contract_firmware, :active)
      new_fw = create(:bio_contract_firmware)

      new_fw.deploy_globally!(percentage: 1)

      expect(old.reload.is_active).to be false
      expect(new_fw.reload.is_active).to be true
    end

    it "scopes the kenosis to its own hardware type: a Gateway release must not blind latest_tree_firmware_id" do
      tree_fw = create(:bio_contract_firmware, :active, :for_tree)
      gateway_fw = create(:bio_contract_firmware, :for_gateway)

      gateway_fw.deploy_globally!(percentage: 100)

      expect(tree_fw.reload.is_active).to be true
      expect(gateway_fw.reload.is_active).to be true
    end

    it "treats untyped (nil) firmware as its own kenosis lane — it neither kills nor is killed by typed releases" do
      tree_fw = create(:bio_contract_firmware, :active, :for_tree)
      untyped_fw = create(:bio_contract_firmware, target_hardware_type: nil)

      untyped_fw.deploy_globally!(percentage: 100)

      expect(tree_fw.reload.is_active).to be true
      expect(untyped_fw.reload.is_active).to be true
    end
  end
end
