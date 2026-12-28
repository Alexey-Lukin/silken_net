# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Mrv::TelemetryLeaf do
  let(:tree) { create(:tree, did: "SNET-000DDF01") }

  # ⚖️ [FW.66 (Б) · S8, `05_02 §E.60`] Версія листа — на рядку; v2 — сирий кадр ефіру.
  describe ".payload_for" do
    let(:raw) { [ 0x000DDF01 ].pack("N") + (1..26).to_a.pack("C*") }
    let(:log) do
      # build: пінений хеш конверта ні на що не вказує, а FK рядка на конверт його в базу не пустить
      build(:telemetry_log, tree: tree, raw_record: raw, qatt_envelope_sha256: ("\x11" * 32).b,
                                        ema_delta_t_s: 3600, growth_points: 38, created_at: Time.utc(2026, 7, 19, 12, 0, 0))
    end

    it "ключі — рівно ті, що судить офлайн-верифікатор (один дім набору)" do
      expect(described_class.payload_for(log).keys.map(&:to_s)).to match_array(LeafPayloadShape::KEYS[2])
    end

    it "device_uid — DID дерева, created_at — UTC з мікросекундами" do
      expect(described_class.payload_for(log)).to include(device_uid: "SNET-000DDF01", created_at: "2026-07-19T12:00:00.000000Z")
    end

    it "v2 декларує версію й несе кадр нижнім hex — і верифікатор приймає його форму" do
      payload = described_class.payload_for(log)

      expect(payload).to include(leaf_version: 2, raw_record: raw.unpack1("H*"))
      expect(LeafPayloadShape.errors(payload.transform_keys(&:to_s))).to be_empty
    end

    # ⚖️ [S8b] Лист v2 несе те, що сервер вивів із кадру: ратчет знищує ключ, тож потім не виведе ніхто.
    it "v2 несе хеш конверта нижнім hex, вхід формули й бали цілим, а не BigDecimal колонки" do
      payload = described_class.payload_for(log)

      expect(payload).to include(qatt_envelope_sha256: "11" * 32, ema_delta_t_s: 3600, growth_points: 38)
      expect(payload[:growth_points]).to be_an(Integer)
    end

    # NULL — «вимір не надіслано»: нуль на його місці заякорив би виміряну нульову паузу, і потім цього не виправити.
    it "паніка без входу формули лишає в листі null, а не нуль" do
      panic = build(:telemetry_log, tree: tree, raw_record: raw, panic: true, ema_delta_t_s: nil, growth_points: 0,
                                    created_at: Time.utc(2026, 7, 19, 12, 0, 0))
      payload = described_class.payload_for(panic)

      expect(payload.fetch(:ema_delta_t_s)).to be_nil
      expect(LeafPayloadShape.errors(payload.transform_keys(&:to_s))).to be_empty
    end

    # Формулу v2 заморожено в LeafPayloadShape; доки v2 чинний, вона ≡ живій формулі сервера на ВСЬОМУ
    # u16. Калібрування E.63 червонить цей пін — і це лист v3, а не правка V2_POINTS.
    it "заморожена формула балів v2 ≡ серверному перерахунку на всьому діапазоні u16" do
      live = ->(ema) { SilkenNet::GrowthPoints.expected_homeostasis_gp(ema) * TelemetryUnpackerService::GROWTH_POINTS_WIRE_SCALE }

      expect((0..0xFFFF).reject { |ema| LeafPayloadShape.v2_credited_points(ema) == live.call(ema) }).to be_empty
    end

    it "невідома версія — неможливий стан, і він падає голосно, а не хешується як v2" do
      [ 1, 3, nil ].each do |version|
        expect { described_class.payload_for(build(:telemetry_log, tree: tree, leaf_version: version)) }
          .to raise_error(ArgumentError, /невідома версія листа #{version.inspect}/)
      end
    end

    it "пінений CID листа v2 (id=42): зміна формули = нова версія на рядку" do
      allow(log).to receive(:id).and_return(42)
      expect(described_class.cid_for(log))
        .to eq("bafkreidfssjggt7lrbd4ryynku26kk5dxhjy4r4ferbaa6fguuyk4qzv5a")
    end
  end

  describe "Tree#did immutability (attr_readonly)" do
    it "переприсвоєння did після створення → raise (лист не «переїжджає»)" do
      expect { tree.did = "SNET-DEADBEEF" }
        .to raise_error(ActiveRecord::ReadonlyAttributeError)
    end
  end
end
