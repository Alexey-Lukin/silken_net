# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe FactoryFlashing::MasterKeySource do
  describe FactoryFlashing::MasterKeySource::EnvAdapter do
    subject(:adapter) { described_class.new }

    around do |example|
      original = ENV["PROVISIONING_MASTER_KEY"]
      example.run
    ensure
      ENV["PROVISIONING_MASTER_KEY"] = original
    end

    it "returns the ENV value when it passes WeakKeyDetector" do
      ENV["PROVISIONING_MASTER_KEY"] = SecureRandom.hex(32)
      expect(adapter.fetch_master_key).to eq(ENV["PROVISIONING_MASTER_KEY"])
    end

    it "raises UnavailableError when ENV is blank" do
      ENV["PROVISIONING_MASTER_KEY"] = nil
      expect { adapter.fetch_master_key }
        .to raise_error(FactoryFlashing::MasterKeySource::UnavailableError, /blank/)
    end

    # HKDF бере ключ побайтно: кожне з цих значень — ІНШИЙ корінь, під яким сесія дошила б плату до «completed».
    {
      "обрізок без двох символів" => ->(key) { key[0..-3] },
      "пробіл у кінці"            => ->(key) { "#{key} " },
      "перенос рядка"             => ->(key) { "#{key}\n" },
      "верхній регістр"           => ->(key) { key.upcase },
      "половина ключа"            => ->(key) { key[0, 32] }
    }.each do |slip, spoil|
      it "raises UnavailableError on a master key mangled in transit: #{slip}" do
        mangled = spoil.call("#{SecureRandom.hex(31)}ff")
        ENV["PROVISIONING_MASTER_KEY"] = mangled

        expect { adapter.fetch_master_key }
          .to raise_error(FactoryFlashing::MasterKeySource::UnavailableError, /64 lowercase hex/) { |error|
            expect(error.message).not_to include(mangled[0, 16])
          }
      end
    end

    it "raises UnavailableError when WeakKeyDetector flags the key" do
      ENV["PROVISIONING_MASTER_KEY"] = "00" * 32
      expect { adapter.fetch_master_key }
        .to raise_error(FactoryFlashing::MasterKeySource::UnavailableError, /rejected/)
    end

    it "raises UnavailableError when ENV is the FIPS-197 test vector" do
      ENV["PROVISIONING_MASTER_KEY"] = "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"
      expect { adapter.fetch_master_key }
        .to raise_error(FactoryFlashing::MasterKeySource::UnavailableError, /rejected/)
    end
  end

  describe FactoryFlashing::MasterKeySource::BitwardenAdapter do
    it "raises NotImplementedError pointing at the design doc" do
      expect { described_class.new.fetch_master_key }
        .to raise_error(NotImplementedError, /SEC\.3.*03_06/)
    end
  end

  describe ".default" do
    it "returns an EnvAdapter instance" do
      expect(described_class.default).to be_a(FactoryFlashing::MasterKeySource::EnvAdapter)
    end
  end

  # Чужий майстер видно лише проти контрольного значення на сесії, що дошила плату: ні KEYB, ні KPUB у базі немає.
  describe ".foreign_witness" do
    let(:tree) { create(:tree) }

    def flashed(device_uid, master:, at: Time.current)
      create(:provisioning_session, :flashed, device_uid:, master:, completed_at: at)
    end

    def witness(master, among: ProvisioningSession.all) = described_class.foreign_witness(among, master_key: master)

    def sessions_of(devices) = ProvisioningSession.where(device_uid: devices)

    it "is nil under the master the last board was flashed with, and names the board under any other" do
      flashed(tree.did, master: "master-1")

      expect(witness("master-1")).to be_nil
      expect(witness("master-2")).to eq(tree.did)
    end

    it "judges by the newest session, whatever order the rows were written in" do
      newest = create(:tree)
      flashed(newest.did, master: "master-2")
      flashed(tree.did, master: "master-1", at: 1.day.ago)

      expect(witness("master-2")).to be_nil
      expect(witness("master-1")).to eq(newest.did)
    end

    # Ратчет міняє ключ дерева, майстер — ні.
    it "survives a rotation of the tree's own key" do
      HardwareKeyService.provision(tree, master_key: "master-1")
      flashed(tree.did, master: "master-1")
      stub_const("ENV", ENV.to_h.merge(HardwareKeyService::FW17_GATE_ENV => "true"))

      expect { HardwareKeyService.rotate(tree.did) }.to change { HardwareKey.find_by!(device_uid: tree.did).aes_key_hex }
      expect(witness("master-1")).to be_nil
      expect(witness("master-2")).to eq(tree.did)
    end

    it "asks only the boards it was given" do
      flashed(tree.did, master: "master-1", at: 1.day.ago)
      flashed(create(:tree).did, master: "master-2")

      expect(witness("master-1", among: sessions_of(tree.did))).to be_nil
      expect(witness("master-2", among: sessions_of(tree.did))).to eq(tree.did)
    end

    # Королеву під новим майстром шиють першою: дерево під старим її вже не почуло б.
    it "lets a Queen testify: she lives on the same master" do
      flashed(tree.did, master: "master-1", at: 1.day.ago)
      queen = create(:gateway)
      flashed(queen.uid, master: "master-2")

      expect(witness("master-2")).to be_nil
      expect(witness("master-1")).to eq(queen.uid)
    end

    # Ключі нового майстра вже на чипі, хоч прогін і впав: плата свідчить про них, а не про минулу прошивку.
    it "believes the keys on the chip when a re-flash of that board failed after writing them" do
      flashed(tree.did, master: "master-1", at: 1.day.ago)
      create(:provisioning_session, device_uid: tree.did, state: "failed", completed_at: Time.current,
                                    master_key_check: HardwareKeyService.derive_master_check(master_key: "master-2"))

      expect(witness("master-2")).to be_nil
      expect(witness("master-1")).to eq(tree.did)
    end

    # Недошита плата за флот не свідчить: її могли відкласти назавжди, і кампанії стали б через брухт.
    it "takes no testimony from a board that was never finished" do
      flashed(tree.did, master: "master-1", at: 1.day.ago)
      create(:provisioning_session, device_uid: create(:tree).did, state: "failed", completed_at: Time.current,
                                    master_key_check: HardwareKeyService.derive_master_check(master_key: "master-2"))

      expect(witness("master-1")).to be_nil
    end

    it "takes no testimony from a plan or a run that failed before the keys" do
      create(:provisioning_session, :supervisor_approved, device_uid: tree.did)
      create(:provisioning_session, :active, device_uid: tree.did).fail_with!("erase refused")

      expect(witness("master-2")).to be_nil
    end

    # Чиїм майстром дошито сесію без значення, не записав ніхто: «чужий» про неї було б вигадкою, а судить попередня.
    it "passes over a completed session that carries no check value" do
      flashed(tree.did, master: "master-1", at: 1.day.ago)
      create(:provisioning_session, device_uid: create(:tree).did, state: "completed", completed_at: Time.current)

      expect(witness("master-1")).to be_nil
      expect(witness("master-2")).to eq(tree.did)
    end

    it "has nothing to compare with on an unflashed fleet, and then needs no master key either" do
      create(:hardware_key, :for_tree)
      stub_const("ENV", ENV.to_h.except("PROVISIONING_MASTER_KEY"))

      expect(described_class.foreign_witness(ProvisioningSession.all)).to be_nil
    end

    # Сервер свого майстра не передає: його копія — в ENV.
    it "judges the server's own master when none is given" do
      flashed(tree.did, master: ENV.fetch("PROVISIONING_MASTER_KEY"))
      expect(described_class.foreign_witness(ProvisioningSession.all)).to be_nil

      stub_const("ENV", ENV.to_h.merge("PROVISIONING_MASTER_KEY" => "the server's other master"))
      expect(described_class.foreign_witness(ProvisioningSession.all)).to eq(tree.did)
    end
  end

  # abstract Base raises NotImplementedError
  describe FactoryFlashing::MasterKeySource::Base do
    it "raises NotImplementedError to enforce adapter contract" do
      expect { described_class.new.fetch_master_key }
        .to raise_error(NotImplementedError, /must implement #fetch_master_key/)
    end
  end
end
