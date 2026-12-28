# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# 🔴 [E.64] Модель вузла живе в `lib/hil`, а не в скрипті `bin/forest_simulator`, саме щоб мати цей файл.
# ⛔ Формула балів, шифр і вікно повтору тут справжні: під стабом приклади були б зелені й на `rand`-версії.
RSpec.describe Hil::SoldierNode do
  let(:soldier) { described_class.new }
  let(:sensors) { { metabolism_s: 1800, voltage_mv: 3300, temperature_c: -4 } }
  let!(:tree) do
    create(:tree, did: "SNET-0000ABCD").tap { |t| create(:hardware_key, device_uid: t.did, aes_key_hex: SecureRandom.hex(16).upcase) }
  end

  before { ENV["TELEMETRY_CCM_ENABLED"] = "true" }

  def land(frame) = TelemetryUnpackerService.call(SilkenNet::LoadTest::TelemetryBatchFactory.record(frame.air, rssi: -61))
  def transmit(node = soldier, **overrides) = node.transmit(tree, **sensors, **overrides)

  it "кадр лягає рядком з усім, що вузол у нього поклав" do
    3.times { land(transmit) }

    expect(tree.telemetry_logs.order(:created_at, :id).last).to have_attributes(
      voltage_mv: 3300, temperature_c: -4, metabolism_s: 1800, ema_delta_t_s: 1800, mesh_ttl: 3, rssi: -61,
      bio_status: "homeostasis", reset_cause: "power_on", panic: false, "firmware_report_semantic?": true,
      firmware_report_contract_id: 0, time_unsynced_fallback: false
    )
  end

  it "до третього зразка каже «не виміряно», далі — згладжений проміжок і бали за ним" do
    frames = [ 1800, 1800, 1800, 7200 ].map { |gap| transmit(metabolism_s: gap) }

    expect(frames.map(&:ema_delta_t_s)).to eq([ 0, 0, 1800, 2880 ])
    expect(frames.map(&:growth_points)).to eq([ 0, 0, 26, 22 ])
  end

  # Заяву вузла сервер перераховує сам, а пару сусідніх кадрів звіряє з кроком фільтра прошивки.
  it "сервер приймає кожен кадр: жодної розбіжності балів, жодного відхилення EMA, жодного повтору" do
    metrics = SilkenNet::Metrics
    watched = [ metrics::GP_CONFORMANCE_MISMATCH_TOTAL, metrics::TELEMETRY_CCM_FC_REPLAY_REJECTED_TOTAL,
                metrics::TELEMETRY_CCM_MIC_FAIL_TOTAL, metrics::TELEMETRY_FRAUD_DETECTED_TOTAL ]
    watched.each { |counter| allow(counter).to receive(:increment) }
    allow(Rails.logger).to receive(:info)

    [ 600, 3600, 7200, 1800, 5000, 900 ].each { |gap| expect { land(transmit(metabolism_s: gap)) }.to change(TelemetryLog, :count).by(1) }

    watched.each { |counter| expect(counter).not_to have_received(:increment) }
    expect(Rails.logger).not_to have_received(:info).with(/рекурентність/)
    expect(tree.telemetry_logs.order(:id).pluck(:growth_points).map(&:to_i)).to eq(points_the_node_claims)
  end

  def points_the_node_claims
    node = described_class.new
    [ 600, 3600, 7200, 1800, 5000, 900 ].map { |gap| transmit(node, metabolism_s: gap).growth_points * 2 }
  end

  # ⊥ Ліхтар: без нього приклад вище був би зелений і на вузлі, який бали ВИГАДУЄ.
  it "вигадану заяву сервер бачить і бали забирає" do
    3.times { land(transmit) }
    allow(SilkenNet::Attractor).to receive(:expected_homeostasis_gp).and_return(31)
    invented = transmit
    allow(SilkenNet::Attractor).to receive(:expected_homeostasis_gp).and_call_original

    expect { land(invented) }.to change(SilkenNet::Metrics::GP_CONFORMANCE_MISMATCH_TOTAL, :get).by(1)
    expect(tree.telemetry_logs.order(:id).last.growth_points).to eq(0)
  end

  describe "перезапуск процесу — повна втрата живлення" do
    # Черга сервера стоїть, а процес тим часом перезапускають — двічі, бо з одним разом мириться й гірше правило.
    it "жоден кадр не губиться, скільки б перезапусків не застала черга" do
      queued = []
      3.times { 3.times { queued << transmit(described_class.new(spoken: { tree.did => queued.last&.frame_counter.to_i })) } }

      expect(queued.map(&:frame_counter).uniq.size).to eq(9)
      expect { queued.reverse_each { |frame| land(frame) } }.to change(TelemetryLog, :count).by(9)
    end

    it "без переліку йде від вершини вікна повтору, а перший номер нового дерева — той самий, що в нової плати" do
      expect(transmit.frame_counter).to eq(2)
      3.times { land(transmit) }

      expect(transmit(described_class.new).frame_counter).to eq(7)
    end

    it "EMA гріється заново, а не вигадується" do
      3.times { land(transmit) }

      expect(transmit(described_class.new)).to have_attributes(ema_delta_t_s: 0, growth_points: 0)
    end

    it "межу сервера бере з епохи чинного ключа: нова епоха лічить спочатку" do
      3.times { land(transmit) }
      tree.hardware_key.update!(epoch: 1)

      expect(transmit(described_class.new).frame_counter).to eq(2)
    end
  end

  it "вузла без ключа не вигадує [SEC.11]" do
    bare = create(:tree)

    expect { soldier.transmit(bare, **sensors) }.to raise_error(described_class::MissingKeyError)
    expect(soldier.transmit(bare, **sensors, strict: false)).to be_nil
  end

  # Копія сталої прошивки: змінив там — почервоніє тут.
  it "гріє EMA стільки ж зразків, скільки прошивка" do
    header = Rails.root.join("firmware/common/ema_filter.h").read

    expect(header[/#define EMA_WARMUP_CYCLES (\d+)/, 1].to_i).to eq(described_class::EMA_WARMUP_SAMPLES)
  end
end
