# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe SilkenNet::LoadTest::Provisioning do
  it "provision-ить runnable кластер (Королева+дерева+ключі+історія) і прибирає його" do
    result = described_class.provision(trees: 3, history_per_tree: 2)

    expect(result.trees.size).to eq(3)
    # Королева = AES-256 (32B) — цим ключем drain-bench шифрує батч.
    expect(result.gateway.hardware_key.binary_key.bytesize).to eq(32)

    result.trees.each do |tree|
      expect(tree.hardware_key.binary_lorenz_seed.bytesize).to eq(32) # distinct K_seed → Lorenz
      expect(tree.telemetry_logs.count).to eq(2)                      # warm previous_lorenz_state
    end

    tree_ids = result.trees.map(&:id)
    described_class.teardown(result)
    expect(::Tree.where(id: tree_ids)).to be_empty
    expect(::Gateway.where(id: result.gateway.id)).to be_empty
  end

  # DID справжнього дерева — хеш UID чипа на всі 32 біти, тож колись він ляже і в діапазон, з якого гарнес роздає свої.
  it "прибирає хвіст власного минулого прогону, а не чуже дерево з DID у своєму діапазоні" do
    described_class.provision(trees: 2) # прогін, що впав до прибирання
    stranger = create(:tree, did: "SNET-0F000010")
    create(:hardware_key, device_uid: stranger.did, aes_key_hex: SecureRandom.hex(16).upcase)
    create(:telemetry_log, tree: stranger)

    fresh = described_class.provision(trees: 1)

    expect(Tree.pluck(:did)).to contain_exactly(stranger.did, fresh.trees.sole.did)
    expect(HardwareKey.pluck(:device_uid)).to contain_exactly(stranger.did, fresh.trees.sole.did, fresh.gateway.uid)
    expect(stranger.telemetry_logs.count).to eq(1)
    expect(Organization.where("name LIKE 'loadtest-%'").count).to eq(1)
  end

  # Коли воркер став, гарнес прибирає ліс, а батчі лишаються в черзі. Під сталим UID їх читала б Королева наступного
  # прогону — ключем, якого для них ніколи не було: сплеск «шахрайства» і жодного рядка.
  it "батч, що лишився в черзі від минулого прогону, Королеві нового не дістається" do
    past = described_class.provision(trees: 1)
    payload, _ip, uid = SilkenNet::LoadTest::DrainBench.send(:batch_jobs, past, 1, 1).sole
    described_class.teardown(past)
    described_class.provision(trees: 1)

    expect { UnpackTelemetryWorker.new.perform(payload, "192.0.2.1", uid) }
      .to change { SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.get(labels: { status: "unknown_device" }) }.by(1)
  end

  it "ensure-ить поточну+наступну місячну партицію (drain пише created_at=now)" do
    described_class.ensure_partitions!
    [ Time.current, 1.month.from_now ].each do |t|
      regclass = ActiveRecord::Base.connection.select_value(
        "SELECT to_regclass('public.telemetry_logs_#{t.strftime('y%Ym%m')}')"
      )
      expect(regclass).to be_present
    end
  end
end
