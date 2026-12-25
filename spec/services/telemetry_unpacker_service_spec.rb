# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe TelemetryUnpackerService, type: :service do
  # build_chunk / build_chunk_with_params / build_panic_chunk /
  # build_ccm_chunk live in spec/support/telemetry_chunk_helper.rb
  # — auto-included for any spec whose path matches *telemetry*.

  let(:did_hex) { "0000ABCD" }
  let(:extracted_did) { format("SNET-%08X", did_hex.to_i(16)) }

  let!(:tree) { create(:tree, did: extracted_did) }
  # [SEC.11] HardwareKey with K_seed is required for every uplink —
  # TelemetryUnpackerService raises MissingLorenzSeedError otherwise.
  let!(:hardware_key) do
    HardwareKey.create!(
      device_uid: extracted_did,
      aes_key_hex: SecureRandom.hex(16).upcase,
      lorenz_seed_hex: SecureRandom.hex(32).upcase
    )
  end

  before do
    tree.create_device_calibration! if tree.device_calibration.nil?
    silence_broadcasts!(:tree_map)
    allow(AlertDispatchService).to receive(:analyze_and_trigger!)
    # [SEC.11] Pin the post-cutover entry-point so attribute-level
    # assertions are stable. Returns [z, x, y, z_final] tuple.
    allow(SilkenNet::Attractor).to receive(:calculate_z_from_state)
      .and_return([ 0.5, 0.1, 0.2, 0.5 ])
  end

# 🔴 [ARCH.41] Доба cold-start деривації мусить іти з моменту ПРИЙОМУ, а не
# обробки. Дефект був вузький і саме тому небезпечний: три ратифіковані
# мітигації ARCH.41 (-A recovery, -B sentinel, -C grace) покривають
# НЕсинхронізований пристрій і WARM-мисматч, а `try_time_sync_recovery`
# гейтований `!cold_start_flag` — тобто рівно на cold-start, де деривація й
# відбувається, ловити мисматч нікому.
describe "[ARCH.41] доба cold-derive береться з ПРИЙОМУ, не з обробки" do
  let(:chunk) { build_chunk(did_hex, -70, 3500, 22, 5, 100, 10, 3) }

  before { allow(SilkenNet::SeedDerivation).to receive(:initial_state).and_call_original }

  it "ретрай ПІСЛЯ межі півночі UTC деривує з доби прийому, а не з доби спроби" do
    received = Time.utc(2026, 8, 20, 23, 59, 30)
    day_of_receipt = received.to_i / 86_400

    # Обробка (чи ретрай) відбувається вже НАСТУПНОЇ доби.
    travel_to(Time.utc(2026, 8, 21, 0, 1, 0)) do
      described_class.call(chunk, nil, received_at: received)
    end

    expect(SilkenNet::SeedDerivation).to have_received(:initial_state)
      .with(anything, day_of_receipt)
    # Ліхтар на РІЗНИЦЮ: без неї пін був би зелений і тоді, коли обидві доби збіглись.
    expect(day_of_receipt).not_to eq(Time.utc(2026, 8, 21, 0, 1, 0).to_i / 86_400)
  end

  it "без мітки прийому чесно падає на добу обробки (bench/HIL-форма)" do
    processing = Time.utc(2026, 8, 21, 0, 1, 0)

    travel_to(processing) do
      described_class.call(chunk, nil)
    end

    expect(SilkenNet::SeedDerivation).to have_received(:initial_state)
      .with(anything, processing.to_i / 86_400)
  end
end

  # [SEC.42 (б)] Частка покриття Σ delta_t — спостереження: гістограма на справжньому шляху
  # конверта, а точкою відліку є прийом ДО цієї обробки, не той, що рухає `mark_seen!`.
  describe "[SEC.42 (б)] частка покриття Σ delta_t" do
    let(:metric) { SilkenNet::Metrics::TELEMETRY_DELTA_T_COVERAGE }

    before { allow(metric).to receive(:observe) }

    it "спостерігає Σ сирих delta_t кадрів дерева проти часу від ПОПЕРЕДНЬОГО прийому" do
      now = Time.utc(2026, 10, 9, 12, 0, 0)
      tree.update_column(:last_seen_at, now - 7200)
      batch = build_chunk(did_hex, -70, 3500, 22, 0, 3600, 10, 3) + build_chunk(did_hex, -70, 3500, 22, 0, 1800, 10, 3)

      travel_to(now) { described_class.call(batch) }

      expect(metric).to have_received(:observe).with(be_within(1e-9).of(0.75)).once
    end

    # [ARCH.59 · сестра ліку 2] Під беклогом відлік — від прийому до прийому: обробка годиною пізніше
    # не роздуває проміжок (обробка дала б 0.5 замість 0.75), а дерево штампується моментом ПРИЙОМУ.
    it "під беклогом рахує від прийому до прийому, не до обробки, і штампує дерево моментом прийому" do
      received = Time.utc(2026, 10, 9, 12, 0, 0)
      tree.update_column(:last_seen_at, received - 7200)
      batch = build_chunk(did_hex, -70, 3500, 22, 0, 3600, 10, 3) + build_chunk(did_hex, -70, 3500, 22, 0, 1800, 10, 3)

      travel_to(received + 3600) { described_class.call(batch, nil, received_at: received) }

      expect(metric).to have_received(:observe).with(be_within(1e-9).of(0.75)).once
      expect(tree.reload.last_seen_at).to be_within(1.second).of(received)
    end

    # Ретрай частково закоміченого конверта: перша спроба вже проштампувала дерево ЦИМ прийомом,
    # тож проміжок нуль — частка мовчить, а не дає «далеко над 1».
    it "мовчить на ретраї того самого прийому" do
      received = Time.utc(2026, 10, 9, 12, 0, 0)
      tree.update_column(:last_seen_at, received)

      travel_to(received + 60) do
        described_class.call(build_chunk(did_hex, -70, 3500, 22, 0, 3600, 10, 3), nil, received_at: received)
      end

      expect(metric).not_to have_received(:observe)
    end

    it "мовчить на першому прийомі дерева" do
      tree.update_column(:last_seen_at, nil)

      described_class.call(build_chunk(did_hex, -70, 3500, 22, 0, 3600, 10, 3))

      expect(metric).not_to have_received(:observe)
    end
  end

  # ⚖️ [FW.49 · «(а)»] Слід коми — лише CCM-ери: ECB-кадр EMA не везе, тож сирий нуль на ньому слідом не є
  # (решта осей — у блоці CCM нижче).
  it "does not observe a coma trace on an ECB frame — it carries no EMA [FW.49]" do
    allow(SilkenNet::Metrics::TELEMETRY_COMA_TRACE_GAP).to receive(:observe)
    tree.update_column(:last_seen_at, 2.hours.ago)

    expect { described_class.call(build_chunk(did_hex, -70, 3500, 22, 0, 0, 10, 3)) }.to change(TelemetryLog, :count).by(1)

    expect(SilkenNet::Metrics::TELEMETRY_COMA_TRACE_GAP).not_to have_received(:observe)
  end

  describe "[FW.57 F2] Lorenz/DCI uses the raw wire temp, not drift-corrected temperature_c" do
    it "passes the RAW wire temp to the attractor; persists the calibrated value" do
      tree.device_calibration.update!(temperature_offset_c: 3.0)
      captured = nil
      allow(SilkenNet::Attractor).to receive(:calculate_z_from_state) do |*args|
        captured = args
        [ 0.5, 0.1, 0.2, 0.5 ]
      end

      described_class.call(build_chunk(did_hex, -70, 3500, 22, 5, 100, 10, 3))

      expect(captured[3]).to eq(22)                       # raw wire temp — NOT 25 (22 + 3 offset)
      expect(TelemetryLog.last.temperature_c).to eq(25.0) # calibrated value still persisted
    end

    it "#lorenz_temperature prefers the threaded raw temp, else falls back to temperature_c" do
      service = described_class.new("", nil)
      expect(service.send(:lorenz_temperature, { temperature_c: 25.0, lorenz_temperature_c: 22 })).to eq(22)
      expect(service.send(:lorenz_temperature, { temperature_c: 22.0 })).to eq(22.0)
    end
  end

  it "returns early when binary_batch is blank" do
    expect { described_class.call(nil) }.not_to change(TelemetryLog, :count)
    expect { described_class.call("") }.not_to change(TelemetryLog, :count)
  end

  it "unpacks a valid 21-byte chunk and creates a telemetry log" do
    chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3)

    expect { described_class.call(chunk) }.to change(TelemetryLog, :count).by(1)

    log = TelemetryLog.last
    expect(log.tree).to eq(tree)
    expect(log.voltage_mv).to eq(3500)
    expect(log.temperature_c).to eq(25.0)
    expect(log.acoustic_events).to eq(5)
    expect(log.metabolism_s).to eq(100)
    expect(log.rssi).to eq(-70)
    expect(log.z_value).to eq(0.5)
    expect(log.mesh_ttl).to eq(3)
    # [L1 QATT] без явного прапора — L0 (legacy/неатестований батч)
    expect(log.gateway_attested).to be(false)
  end

  it "writes an ECB row as a v1 leaf — Z, no raw frame [FW.66 (Б) · S8]" do
    described_class.call(build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3))
    expect([ TelemetryLog.last.leaf_version, TelemetryLog.last.raw_record ]).to eq([ 1, nil ])
  end

  # ⚖️ [FW.66 (Б) · S8b] Доказ походження один на батч — і на ECB-рядку (лист v1 його не несе, рядок — так).
  it "stamps the stored envelope hash on the row, and nil for a batch without one [S8b]" do
    sha = QattEnvelope.record!(envelope: "\x02".b + Random.bytes(96), gateway: create(:gateway),
                               public_key_hex: "ab" * 32, received_at: Time.current)

    described_class.call(build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3), nil, gateway_attested: true, qatt_envelope_sha256: sha)
    expect(TelemetryLog.last.qatt_envelope_sha256).to eq(sha)

    described_class.call(build_chunk(did_hex, -70, 3500, 25, 5, 101, 0, 3))
    expect(TelemetryLog.last.qatt_envelope_sha256).to be_nil
  end

  # [FW.29] PanicFlag (біт 7 StatusByte) персиститься — панічність queryable,
  # relayed_via_mesh? знає стартовий TTL (3 normal / 5 panic)
  it "does not mark a normal packet as panic (PanicFlag bit 7 = 0)" do
    chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3)
    described_class.call(chunk)
    expect(TelemetryLog.last.panic).to be(false)
  end

  # [L1 QATT] Походження батча протягується у кожен рядок (05_02 ladder L1)
  # [ARCH.109] Непідписаний батч доводить Королеву лише рядком, що ліг, — а аварійний протокол питає `online?`
  # шлюзу тим самим кадром. Штамп після циклу читав би її мовчазною рівно на першому кадрі після тиші.
  it "stamps the Queen of an unsigned batch before the frame's alert dispatch asks whether she is online" do
    gateway = create(:gateway, last_seen_at: nil)
    online_at_dispatch = nil
    allow(AlertDispatchService).to receive(:analyze_and_trigger!) { online_at_dispatch = Gateway.find(gateway.id).online? }

    described_class.call(build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3), gateway.id)

    expect(online_at_dispatch).to be(true)
  end

  it "stamps gateway_attested on every row when the batch was Queen-attested" do
    chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3)

    expect { described_class.call(chunk, nil, gateway_attested: true) }
      .to change(TelemetryLog, :count).by(1)

    expect(TelemetryLog.last.gateway_attested).to be(true)
  end

  it "rejects sensor data outside safe voltage range" do
    chunk = build_chunk(did_hex, -70, 5001, 25, 5, 100, 0, 3)

    expect { described_class.call(chunk) }.not_to change(TelemetryLog, :count)
  end

  # Гарячого краю тут немає навмисно: 127 — стеля самого дроту, тож «занадто гаряче» він сказати не вміє.
  it "rejects sensor data below the safe temperature range" do
    chunk = build_chunk(did_hex, -70, 3500, -46, 5, 100, 0, 3)

    expect { described_class.call(chunk) }.not_to change(TelemetryLog, :count)
  end

  # 🔴 На стелі 90 найгарячіша пожежа виглядала як шум АЦП: ні рядка, ні тривоги, а черговому — P0 «fraud».
  # Наскрізно й навмисно: `alert_dispatch_service_spec` подає 95 °C через instance_double, тобто рядком, якого
  # розпакувальник тоді не створював.
  describe "the hot edge of the wire is a measurement, not ADC noise" do
    before do
      allow(AlertDispatchService).to receive(:analyze_and_trigger!).and_call_original
      allow(EmergencyResponseService).to receive(:call)
      allow(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).to receive(:increment)
    end

    [ 91, 127 ].each do |celsius|
      it "raises fire_detected from an ECB frame at #{celsius} °C and never counts it as fraud" do
        expect { described_class.call(build_chunk(did_hex, -70, 3300, celsius, 0, 3600, 18, 3)) }
          .to change(TelemetryLog, :count).by(1)
          .and change { tree.ews_alerts.alert_type_fire_detected.count }.by(1)

        expect(TelemetryLog.last.temperature_c).to eq(celsius)
        expect(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).not_to have_received(:increment)
      end
    end

    # Плату із заводу могли повісити, а зареєструвати забути: мовчання такої сторож тиші не стереже, тож хоч пожежу з
    # неї мусить бути чути (⚖️ 2026-12-25, `04_01 §2`).
    it "raises it from a board nobody has registered at its tree yet" do
      tree.update!(status: :dormant, latitude: nil, longitude: nil)

      expect { described_class.call(build_chunk(did_hex, -70, 3300, 91, 0, 3600, 18, 3)) }
        .to change { tree.ews_alerts.alert_type_fire_detected.count }.by(1)
      expect(tree.reload).to be_dormant.and be_fresh_signal
    end

    # Стеля приходить із прошивки, тож рівність пінимо читанням її заголовка, а не двома коментарями.
    it "takes its upper bound from the clamp in firmware/common/adc_convert.h" do
      header = Rails.root.join("firmware/common/adc_convert.h").read
      expect(header[/if \(celsius > (\d+)\) return \1;/, 1]&.to_i).to eq(described_class::SAFE_TEMP_RANGE.max)
    end
  end

  # [FW.50] Сентинел температури — лише CCM-ери: ECB-розбір і далі судить −128 межею
  # `SAFE_TEMP_RANGE`, тож межа ер не протікає (ECB-байт не латали — там він вхід ρ Лоренца).
  it "still rejects the CCM temperature sentinel on the ECB path" do
    chunk = build_chunk(did_hex, -70, 3500, described_class::CCM_TEMP_UNMEASURED_C, 5, 100, 0, 3)

    expect { described_class.call(chunk) }.not_to change(TelemetryLog, :count)
  end

  # 🔴 [FW.2] Королева бере DID запису з самого кадру, тож у чесному вони рівні завжди. CCM-запис, розрізаний по 21 байту,
  # несе справжній DID лише ззовні: далі стоять байти шифротексту — тут вони читаються як 3300 мВ і 79 °C.
  it "never reads a record whose inner DID is not the record's own — no invented row, no invented fire" do
    allow(AlertDispatchService).to receive(:analyze_and_trigger!).and_call_original
    allow(EmergencyResponseService).to receive(:call)
    ccm_record = [ did_hex.to_i(16), 70 ].pack("NC") + [ 0x42, 0, 7 ].pack("CCn") + [ 3300, 79 ].pack("nc") + "\x00".b * 19

    expect { described_class.call(ccm_record) }.not_to change(TelemetryLog, :count)
    expect(tree.ews_alerts).to be_empty
  end

  it "skips chunks shorter than 21 bytes" do
    chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3)[0..19]

    expect { described_class.call(chunk) }.not_to change(TelemetryLog, :count)
  end

  it "skips unknown DIDs not found in registry" do
    chunk = build_chunk("FFFFFFFF", -70, 3500, 25, 5, 100, 0, 3)

    expect { described_class.call(chunk) }.not_to change(TelemetryLog, :count)
  end

  # ⊕ [DOC-T.131 · W1] Зарахування балів у гаманець (і відро ліміту E.64) знято разом із гаманцем; бали
  # кадру лишаються в рядку телеметрії й листі якоря (Б4).
  it "stores the growth points on the row (×2 backend upscale)" do
    # [FW.29-PACK] wire status_byte = 10 (homeostasis, gp=10) → stored gp = 20
    chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 10, 3)

    expect { described_class.call(chunk) }.to change(TelemetryLog, :count).by(1)
    expect(TelemetryLog.last.growth_points).to eq(20)
  end

  it "calls AlertDispatchService to analyze telemetry" do
    chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3)

    described_class.call(chunk)

    # [FW.65] ECB-шлях подає ширину свого дроту — 14 біт contract-id.
    expect(AlertDispatchService).to have_received(:analyze_and_trigger!)
      .with(an_instance_of(TelemetryLog), fw_report_id_mask: TelemetryLog::FW_REPORT_ID_MASK, received_at: nil)
  end

  # Без цього батч, що перечекав відмову бази, датував би пожежу часом обробки, і протокол лічив би від нього вікно.
  it "hands the alerting service the moment the batch was received" do
    received_at = 3.hours.ago

    described_class.call(build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3), received_at: received_at)

    expect(AlertDispatchService).to have_received(:analyze_and_trigger!)
      .with(an_instance_of(TelemetryLog), hash_including(received_at: received_at))
  end

  context "when transaction rolls back (P1-7 phantom job prevention)" do
    # [INF.26] Та сама межа, лише для лічильника: Prometheus-реєстр не транзакційний,
    # тож інкремент, зроблений усередині блоку, ПЕРЕЖИВАЄ rollback — і метрика з
    # докстрінгом «processed» звітувала б чанки, яких у БД немає. Пін цілиться в
    # `.increment` саме тому, що жоден інший приклад цього не побачить: розходження
    # тихе обабіч (лічильник росте, рядка немає, помилки немає).
    it "does not count a chunk that never committed" do
      chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3)
      allow_any_instance_of(described_class).to receive(:check_firmware_mismatch!).and_raise(ActiveRecord::RecordInvalid)
      allow(Rails.logger).to receive(:error).with(/Telemetry Error/)
      allow(SilkenNet::Metrics::TELEMETRY_PROCESSED_TOTAL).to receive(:increment)

      described_class.call(chunk)

      expect(SilkenNet::Metrics::TELEMETRY_PROCESSED_TOTAL).not_to have_received(:increment)
    end

    # Позитивна половина — інакше пін вище зелений і на знятому інкременті
    # (§Guard-craft: мутація в ОБИДВА боки, «не рахує» доводить лише половину).
    it "counts a chunk that did commit" do
      chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3)
      allow(SilkenNet::Metrics::TELEMETRY_PROCESSED_TOTAL).to receive(:increment)

      described_class.call(chunk)

      expect(SilkenNet::Metrics::TELEMETRY_PROCESSED_TOTAL).to have_received(:increment).once
    end
  end

  describe "[ARCH.54] DID=0 у батчі — retired" do
    let!(:gateway) { create(:gateway) }

    it "дропає DID=0x00000000 без TelemetryLog і без GatewayTelemetryWorker" do
      # Пульс Королеви живе у ПІДПИСАНОМУ QATT-v2 header'і
      # (UnpackTelemetryWorker#enqueue_envelope_health), не псевдодеревом:
      # стара милиця читалась Солдатськими офсетами і брехала полями.
      chunk = build_chunk("00000000", -70, 3500, 25, 5, 100, 0, 3)
      before_jobs = GatewayTelemetryWorker.jobs.size

      expect { described_class.call(chunk, gateway.id) }.not_to change(TelemetryLog, :count)

      expect(GatewayTelemetryWorker.jobs.size).to eq(before_jobs)
    end
  end

  describe "[FW.18b] TTL-байт як бітфілд [thr_invalid:5 | TTL:3]" do
    # Freeze-contract: ці ж golden-байти заморожені у firmware
    # (test_soldier_logic.c, test_fw18b_pack_golden_wire) — One-Home
    # firmware/common/ttl_byte.h. 0x3B = Pack(ttl=3, invalid=7);
    # 0xFD = Pack(ttl=5, invalid=31, wire-сатурація). [HW.30] Prometheus-метрику
    # знято (TinyML на Солдаті паркується, писача немає) — декодування й
    # warn-лог лишаються сторожею старої прошивки, їх і пінимо.

    it "маскує mesh_ttl до нижніх 3 біт і логує ненульовий звіт лічильника" do
      chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 0x3B)

      allow(Rails.logger).to receive(:warn).and_call_original
      described_class.call(chunk)

      expect(Rails.logger).to have_received(:warn).with(/FW\.18b.*#{extracted_did}.*лічильник 7/)
      expect(TelemetryLog.last.mesh_ttl).to eq(3)
    end

    it "читає wire-сатурований лічильник 31 при panic-TTL 5 і каже про сатурацію" do
      chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 0xFD)

      allow(Rails.logger).to receive(:warn).and_call_original
      described_class.call(chunk)

      expect(Rails.logger).to have_received(:warn).with(/лічильник 31 \(wire-сатурація/)
      expect(TelemetryLog.last.mesh_ttl).to eq(5)
    end

    it "legacy-байт (чистий TTL, лічильник 0) не пише FW.18b-логу" do
      chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3)

      allow(Rails.logger).to receive(:warn).and_call_original
      described_class.call(chunk)

      expect(TelemetryLog.last.mesh_ttl).to eq(3)
      expect(Rails.logger).not_to have_received(:warn).with(/FW\.18b/)
    end
  end

  describe "interpret_status" do
    it "maps status codes 1, 2, 3 to stress, anomaly, vm_error" do
      # [FW.29-PACK] Status byte layout: [PanicFlag:1 (bit 7) | Status:2 (bits 6..5) | GP:5 (bits 4..0)]
      # code 1 → :stress (status_byte = 0b010_00000 = 32)
      chunk_stress = build_chunk(did_hex, -70, 3500, 25, 5, 100, 32, 3)
      described_class.call(chunk_stress)
      log = TelemetryLog.last
      expect(log.bio_status).to eq("stress")

      # code 2 → :anomaly (status_byte = 0b100_00000 = 64)
      chunk_anomaly = build_chunk(did_hex, -70, 3500, 25, 5, 100, 64, 3)
      described_class.call(chunk_anomaly)
      log = TelemetryLog.last
      expect(log.bio_status).to eq("anomaly")

      # code 3 → :vm_error (status_byte = 0b110_00000 = 96 = BIO_STATUS_VM_ERROR 0x60)
      chunk_vm_error = build_chunk(did_hex, -70, 3500, 25, 5, 100, 96, 3)
      described_class.call(chunk_vm_error)
      log = TelemetryLog.last
      expect(log.bio_status).to eq("vm_error")
    end
  end

  describe "error handling" do
    it "logs error and continues when process_chunk raises" do
      allow(SilkenNet::Attractor).to receive(:calculate_z_from_state).and_raise(StandardError.new("test error"))

      chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3)

      allow(Rails.logger).to receive(:error).with(/Telemetry Error/)
      expect { described_class.call(chunk) }.not_to raise_error
      expect(Rails.logger).to have_received(:error).with(/Telemetry Error/)
    end
  end

  # 🔴 [ARCH.45] Збій бази — не битий кадр. ECB дедупу кадрів не має, тож ретрай законний, лише доки не ліг жоден
  # рядок: інакше він подвоїв би решту й крокнув би ланцюг Лоренца вдруге.
  describe "database failure inside an ECB batch" do
    let(:batch) { Array.new(2) { build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3) }.join }

    # `outcomes` — що стається з кожним чанком по черзі.
    def database_answers(*outcomes)
      allow_any_instance_of(described_class).to receive(:check_firmware_mismatch!) do
        raise ActiveRecord::ConnectionFailed, "server closed the connection" if outcomes.shift == :down
      end
    end

    it "raises when no row was committed, so the job is retried instead of reported as done" do
      database_answers(:down, :down)

      expect { described_class.call(batch) }.to raise_error(ActiveRecord::ConnectionFailed)
    end

    it "keeps a partly committed batch — a retry would double its rows" do
      database_answers(:up, :down)

      expect(described_class.call(batch)).to have_attributes(records: 2, committed: 1)
    end
  end

  # 🔴 [SEC.11 · ARCH.45] Дерево в реєстрі без зерна (factory:flash створив, сесія не дійшла; ключ знищено) — дефект
  # ОДНОГО вузла. Доти його виняток летів крізь цикл: кадри до нього вже лежали в базі, після — не лягали ніколи, а
  # кожен повтор джоби клав перші ще раз (бали, листя якоря, ланцюг Лоренца) — на 16-годинних повторах до 14 разів.
  describe "a tree without a seed inside an ECB batch" do
    def frame(hex) = build_chunk(hex, -70, 3500, 25, 5, 100, 0, 3)

    before do
      create(:tree, did: "SNET-0000BEEF") # у реєстрі є, ключа немає
      last = create(:tree, did: "SNET-0000CAFE")
      create(:hardware_key, device_uid: last.did, aes_key_hex: SecureRandom.hex(16).upcase)
    end

    it "costs that tree its frame, not the frames after it — and asks for no retry" do
      summary = nil
      expect { summary = described_class.call(frame(did_hex) + frame("0000BEEF") + frame("0000CAFE")) }
        .to change(TelemetryLog, :count).by(2)

      expect(summary).to have_attributes(records: 3, committed: 2)
      expect(TelemetryLog.joins(:tree).pluck("trees.did")).to contain_exactly(extracted_did, "SNET-0000CAFE")
    end

    # Повтору не буде, тож про загублений кадр мусить сказати хтось інший: доти це робив сам піднятий виняток.
    it "tells a human about the frame it dropped" do
      allow(SilkenNet::SentryReport).to receive(:capture)

      described_class.call(frame(did_hex) + frame("0000BEEF"))

      expect(SilkenNet::SentryReport).to have_received(:capture)
        .with(an_instance_of(TelemetryUnpackerService::MissingLorenzSeedError).and(having_attributes(message: /SNET-0000BEEF/)))
    end
  end

  # Спостерігачі біжать ПІСЛЯ запису рядків: їхній збій не сміє повертати батч на повтор — ECB подвоїв би рядки.
  it "does not send a written batch back for a retry because a gauge failed" do
    allow(Telemetry::DeltaTCoverage).to receive(:ratio).and_raise(ZeroDivisionError, "прилад")

    expect(described_class.call(build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3))).to have_attributes(committed: 1)
  end

  describe "edge cases from coverage enhancement" do
    let(:organization) { create(:organization) }
    let(:cluster) { create(:cluster, organization: organization) }
    let(:gateway) { create(:gateway, :online, cluster: cluster) }

    # build_chunk_with_params is provided by TelemetryChunkHelper
    # (spec/support/telemetry_chunk_helper.rb).

    before do
      allow(GatewayTelemetryWorker).to receive(:perform_async)
    end

    describe "queen_uid branch" do
      it "processes chunks without gateway" do
        hex_did = tree.did.gsub("SNET-", "")

        chunk = build_chunk_with_params(did_hex: hex_did, voltage: 4200, temp: 22)
        service = described_class.new(chunk, nil)

        expect { service.perform }.not_to raise_error
      end

      it "sets queen_uid from gateway when gateway is present" do
        tree_r2 = create(:tree, did: format("SNET-%08X", "0000AB01".to_i(16)), cluster: cluster)
        tree_r2.create_device_calibration! if tree_r2.device_calibration.nil?
        HardwareKey.create!(device_uid: tree_r2.did, aes_key_hex: SecureRandom.hex(16).upcase, lorenz_seed_hex: SecureRandom.hex(32).upcase)

        did_int = "0000AB01".to_i(16)
        did_bytes = [ did_int ].pack("N")
        rssi_byte = [ 65 ].pack("C")
        pad = [ 0 ].pack("n") + "\x00\x00"
        payload = [ did_int, 3800, 22, 0, 100, 0x05, 3, pad ].pack("N n c C n C C a4")
        chunk = did_bytes + rssi_byte + payload

        service = described_class.new(chunk, gateway.id)
        service.perform

        log = tree_r2.telemetry_logs.last
        expect(log).not_to be_nil
        expect(log.queen_uid).to eq(gateway.uid)
      end
    end

    describe "interpret_status else branch" do
      it "handles unrecognized status codes gracefully" do
        service = described_class.new("", nil)
        result = service.send(:interpret_status, 0)
        expect(result).to eq(:homeostasis)

        result1 = service.send(:interpret_status, 1)
        expect(result1).to eq(:stress)

        result2 = service.send(:interpret_status, 2)
        expect(result2).to eq(:anomaly)

        result3 = service.send(:interpret_status, 3)
        expect(result3).to eq(:vm_error)
      end

      it "returns nil for an undefined status code" do
        service = described_class.new("", nil)
        result = service.send(:interpret_status, 99)
        expect(result).to be_nil
      end
    end

    describe "check_firmware_mismatch!" do
      let!(:active_firmware) { create(:bio_contract_firmware, :active, target_hardware_type: "Tree") }

      it "skips when reported_firmware_id is blank" do
        service = described_class.new("", nil)
        expect {
          service.send(:check_firmware_mismatch!, tree, nil)
        }.not_to raise_error
      end

      it "skips when latest firmware id is nil" do
        service = described_class.new("", nil)
        BioContractFirmware.update_all(is_active: false)

        expect {
          service.send(:check_firmware_mismatch!, tree, 999)
        }.not_to raise_error
      end

      # [SEC.20] Порівнюється ЛИШЕ нова семантика (semantic-біт): legacy-кадри
      # несуть C-image константу — пряме порівняння з contract-id було
      # яблуками-з-грушами (вічний fw_pending після 1-ї кампанії).
      it "skips a legacy report (no semantic bit) — C-image id is not a contract id" do
        service = described_class.new("", nil)
        service.send(:check_firmware_mismatch!, tree, 0x0001)

        expect(tree.reload.firmware_update_status).not_to eq("fw_pending")
      end

      it "skips when reported contract matches latest (modulo 14 bits)" do
        service = described_class.new("", nil)
        report = TelemetryLog::FW_REPORT_SEMANTIC_BIT |
                 (active_firmware.id & TelemetryLog::FW_REPORT_ID_MASK)
        expect {
          service.send(:check_firmware_mismatch!, tree, report)
        }.not_to raise_error
        expect(tree.reload.firmware_update_status).not_to eq("fw_pending")
      end

      # 🔴 [ARCH.85] Приклад перецілено з ДІЇ на СПОСТЕРЕЖЕННЯ (присуд власника
      # 2026-08-14). Він цементував поведінку тракту, який до фіксу форми
      # завантаження прошивки не біг ЖОДНОГО разу: писальників
      # `target_hardware_type` було нуль, тож `latest_tree_firmware_id` завжди
      # віддавав nil. Тобто «дерево позначається `fw_pending`» було твердженням
      # про код, а не про систему — і перший реальний прогін стався б у полі.
      #
      # ⚠️ Пін тримає ОБИДВІ половини присуду: розбіжність ПОМІЧЕНА (лог) і стан
      # НЕ змінений. Без другої половини повернення `update_all` пройшло б зеленим.
      it "помічає розбіжність, але НЕ міняє стан дерева" do
        service = described_class.new("", nil)
        stale = TelemetryLog::FW_REPORT_SEMANTIC_BIT |
                ((active_firmware.id + 999) & TelemetryLog::FW_REPORT_ID_MASK)

        allow(Rails.logger).to receive(:info).with(/ARCH\.85 OTA Mismatch/)
        service.send(:check_firmware_mismatch!, tree, stale)

        expect(Rails.logger).to have_received(:info).with(/ARCH\.85 OTA Mismatch/)
        expect(tree.reload.firmware_update_status).to eq("fw_idle")
      end

      # [ARCH.59] Обидві ноги `fw_pending` чекають ЧИСЛА з живого флоту, а лог вище — рівня info, якого прод не пише.
      # Лічиться закомічений кадр (межа INF.26): відкочений ретрай принесе ще раз.
      describe "fleet counter" do
        let(:metric) { SilkenNet::Metrics::TELEMETRY_FIRMWARE_MISMATCH_TOTAL }

        def frame_reporting(contract_id)
          report = TelemetryLog::FW_REPORT_SEMANTIC_BIT | (contract_id & TelemetryLog::FW_REPORT_ID_MASK)
          build_chunk_with_params(did_hex: did_hex, firmware_id: report)
        end

        before { allow(metric).to receive(:increment) }

        it "counts a committed frame that reports another contract, and stays silent on the current one" do
          described_class.call(frame_reporting(active_firmware.id))
          expect(metric).not_to have_received(:increment)

          described_class.call(frame_reporting(active_firmware.id + 1))
          expect(metric).to have_received(:increment).once
        end

        # Збій настає ПІСЛЯ звірки, у тій самій транзакції — інакше приклад був би зелений і з інкрементом усередині неї.
        it "does not count a frame whose row was rolled back after the check" do
          service = described_class.new(frame_reporting(active_firmware.id + 1))
          allow(service).to receive(:check_firmware_mismatch!).and_wrap_original do |check, *args, **options|
            expect(check.call(*args, **options)).to be(true)
            raise StandardError, "rolled back"
          end

          expect { service.perform }.not_to change(TelemetryLog, :count)
          expect(metric).not_to have_received(:increment)
        end
      end

      # [FW.65] CCM везе contract-id7 — лише залишок за модулем 128. Порівняння за 14 бітами
      # давало хибний mismatch на КОЖНОМУ CCM-аплінку, щойно `BioContractFirmware.id ≥ 128`.
      context "when the report came over the CCM wire (id7)" do
        let(:ccm_mask) { TelemetryLog::FW_REPORT_CCM_ID_MASK }
        # «Останній» і ≥ 128 за побудовою: послідовність тестової БД давно за сотнями.
        let!(:latest) do
          create(:bio_contract_firmware, :active, target_hardware_type: "Tree",
                                                   id: BioContractFirmware.maximum(:id).to_i + 200)
        end

        before { allow(Rails.logger).to receive(:info) }

        it "is not a mismatch when id7 ≡ latest (mod 128), even with latest id ≥ 128" do
          report = TelemetryLog::FW_REPORT_SEMANTIC_BIT | (latest.id & ccm_mask)

          described_class.new("", nil).send(:check_firmware_mismatch!, tree, report, id_mask: ccm_mask)

          expect(Rails.logger).not_to have_received(:info).with(/ARCH\.85 OTA Mismatch/)
        end

        it "still sees a real mismatch and names the residue as a residue" do
          residue = (latest.id + 1) & ccm_mask
          report = TelemetryLog::FW_REPORT_SEMANTIC_BIT | residue

          described_class.new("", nil).send(:check_firmware_mismatch!, tree, report, id_mask: ccm_mask)

          expect(Rails.logger).to have_received(:info).with(/contract #{residue} \(mod 128\) != latest #{latest.id}/)
        end
      end

      it "does not mark tree as fw_pending when already fw_pending" do
        Tree.where(id: tree.id).update_all(firmware_update_status: :fw_pending)
        service = described_class.new("", nil)
        stale = TelemetryLog::FW_REPORT_SEMANTIC_BIT |
                ((active_firmware.id + 999) & TelemetryLog::FW_REPORT_ID_MASK)
        service.send(:check_firmware_mismatch!, tree, stale)

        expect(tree.reload.firmware_update_status).to eq("fw_pending")
      end
    end

    describe "firmware_version_id assignment" do
      it "sets firmware_version_id when firmware_id is positive" do
        tree_r2 = create(:tree, did: format("SNET-%08X", "0000AB01".to_i(16)), cluster: cluster)
        tree_r2.create_device_calibration! if tree_r2.device_calibration.nil?
        HardwareKey.create!(device_uid: tree_r2.did, aes_key_hex: SecureRandom.hex(16).upcase, lorenz_seed_hex: SecureRandom.hex(32).upcase)

        did_int = "0000AB01".to_i(16)
        did_bytes = [ did_int ].pack("N")
        rssi_byte = [ 65 ].pack("C")
        pad = [ 42 ].pack("n") + "\x00\x00"
        payload = [ did_int, 3800, 22, 0, 100, 0x05, 3, pad ].pack("N n c C n C C a4")
        chunk = did_bytes + rssi_byte + payload

        service = described_class.new(chunk, gateway.id)
        service.perform

        log = tree_r2.telemetry_logs.last
        expect(log.firmware_version_id).to eq(42)
      end

      it "sets firmware_version_id to nil when firmware_id is zero" do
        tree_r2 = create(:tree, did: format("SNET-%08X", "0000AB01".to_i(16)), cluster: cluster)
        tree_r2.create_device_calibration! if tree_r2.device_calibration.nil?
        HardwareKey.create!(device_uid: tree_r2.did, aes_key_hex: SecureRandom.hex(16).upcase, lorenz_seed_hex: SecureRandom.hex(32).upcase)

        did_int = "0000AB01".to_i(16)
        did_bytes = [ did_int ].pack("N")
        rssi_byte = [ 65 ].pack("C")
        pad = [ 0 ].pack("n") + "\x00\x00"
        payload = [ did_int, 3800, 22, 0, 100, 0x05, 3, pad ].pack("N n c C n C C a4")
        chunk = did_bytes + rssi_byte + payload

        service = described_class.new(chunk, gateway.id)
        service.perform

        log = tree_r2.telemetry_logs.last
        expect(log.firmware_version_id).to be_nil
      end
    end

    describe "latest_tree_firmware_id caching" do
      it "caches the result across calls" do
        create(:bio_contract_firmware, :active, target_hardware_type: "Tree")
        service = described_class.new("", nil)

        first_call = service.send(:latest_tree_firmware_id)
        second_call = service.send(:latest_tree_firmware_id)

        expect(first_call).to eq(second_call)
      end
    end

    describe "valid_sensor_data? range checks" do
      it "rejects out-of-range voltage" do
        service = described_class.new("", nil)
        data = [ 0, 6000, 22, 5, 120, 0, 5, "\x00\x00\x00\x00" ]
        expect(service.send(:valid_sensor_data?, data)).to be false
      end

      it "rejects out-of-range temperature" do
        service = described_class.new("", nil)
        data = [ 0, 4200, -46, 5, 120, 0, 5, "\x00\x00\x00\x00" ]
        expect(service.send(:valid_sensor_data?, data)).to be false
      end

      it "accepts valid sensor data" do
        service = described_class.new("", nil)
        data = [ 0, 4200, 22, 5, 120, 0, 5, "\x00\x00\x00\x00" ]
        expect(service.send(:valid_sensor_data?, data)).to be true
      end

      it "accepts voltage at lower boundary (0 mV)" do
        service = described_class.new("", nil)
        data = [ 0, 0, 22, 5, 120, 0, 5, "\x00\x00\x00\x00" ]
        expect(service.send(:valid_sensor_data?, data)).to be true
      end

      it "accepts voltage at upper boundary (5000 mV)" do
        service = described_class.new("", nil)
        data = [ 0, 5000, 22, 5, 120, 0, 5, "\x00\x00\x00\x00" ]
        expect(service.send(:valid_sensor_data?, data)).to be true
      end

      it "rejects voltage just above upper boundary (5001 mV)" do
        service = described_class.new("", nil)
        data = [ 0, 5001, 22, 5, 120, 0, 5, "\x00\x00\x00\x00" ]
        expect(service.send(:valid_sensor_data?, data)).to be false
      end

      it "accepts temperature at lower boundary (-45°C)" do
        service = described_class.new("", nil)
        data = [ 0, 3500, -45, 5, 120, 0, 5, "\x00\x00\x00\x00" ]
        expect(service.send(:valid_sensor_data?, data)).to be true
      end

      it "accepts temperature at upper boundary (127°C — the ceiling of the wire itself)" do
        service = described_class.new("", nil)
        data = [ 0, 3500, 127, 5, 120, 0, 5, "\x00\x00\x00\x00" ]
        expect(service.send(:valid_sensor_data?, data)).to be true
      end

      it "rejects temperature just below lower boundary (-46°C)" do
        service = described_class.new("", nil)
        data = [ 0, 3500, -46, 5, 120, 0, 5, "\x00\x00\x00\x00" ]
        expect(service.send(:valid_sensor_data?, data)).to be false
      end
    end

    describe "check_metabolic_divergence! [E.63/E.64 — metabolic-channel conformance]" do
      let(:service) { described_class.new("", nil) }
      let(:tree)    { create(:tree, did: format("SNET-%08X", "0000AC20".to_i(16))) }

      # FW.29-PACK byte 10: [PanicFlag:1 | status:2 | growth_points:5].
      def status_byte_for(status_code, growth_points)
        (status_code << 5) | (growth_points & 0x1F)
      end

      it "stays silent for a conformant homeostasis packet (GP within 5..31)" do
        allow(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).to receive(:increment)
        service.send(:check_metabolic_divergence!, tree, { bio_status: :homeostasis }, status_byte_for(0, 18))
        expect(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).not_to have_received(:increment)
      end

      it "flags a homeostasis packet whose GP is below the metabolic floor (GP < 5)" do
        # firmware pack_status_byte clamps homeostasis GP to ≥ 5; GP=3 cannot come
        # from current firmware → a corrupt/forged StatusByte.
        allow(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).to receive(:increment)
        service.send(:check_metabolic_divergence!, tree, { bio_status: :homeostasis }, status_byte_for(0, 3))
        expect(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).to have_received(:increment)
      end

      # 🔴 [ARCH.102 / SILENCE-1] Пара `status = 0, GP = 0` — ОГОЛОШЕНИЙ регістр «я тут,
      # але метаболізм не виміряно», який прошивка пакує окремою гілкою. Доти цей гард
      # читав її як порушення смуги, тобто оголошував чесну відмову ШАХРАЙСТВОМ — а на
      # незатактованому календарі вона йде щоцикла (FW.49), тож fraud-канал ставав
      # вічно-червоним, тобто безмовним.
      #
      # ⊥ Ліхтар (без нього фікс не відрізнити від «просто розширили смугу»): сусідній
      # приклад вище лишається ЧЕРВОНИМ на `GP = 3`. Приймається рівно нуль — оголошене
      # значення, — а не «все, що менше за GP_HOMEO_MIN».
      it "stays silent for the DECLARED 'metabolism not measured' pulse (status 0, GP 0) [ARCH.102]" do
        allow(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).to receive(:increment)
        sentinel = status_byte_for(0, SilkenNet::Attractor::GP_UNMEASURED)
        service.send(:check_metabolic_divergence!, tree, { bio_status: :homeostasis }, sentinel)
        expect(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).not_to have_received(:increment)
      end

      it "stays silent for a conformant stress packet (GP == 1)" do
        allow(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).to receive(:increment)
        service.send(:check_metabolic_divergence!, tree, { bio_status: :stress }, status_byte_for(1, 1))
        expect(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).not_to have_received(:increment)
      end

      it "flags a stress packet whose GP is not the survival floor (GP ≠ 1)" do
        allow(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).to receive(:increment)
        service.send(:check_metabolic_divergence!, tree, { bio_status: :stress }, status_byte_for(1, 7))
        expect(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).to have_received(:increment)
      end

      it "does not flag anomaly/vm_error — GP already neutralised by emission_eligible_growth_points" do
        allow(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).to receive(:increment)
        service.send(:check_metabolic_divergence!, tree, { bio_status: :anomaly }, status_byte_for(2, 9))
        service.send(:check_metabolic_divergence!, tree, { bio_status: :vm_error }, status_byte_for(3, 31))
        expect(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).not_to have_received(:increment)
      end
    end

    # 🔴 [UI.16] `Summary` — одиниця живої стрічки. Пінимо ДВІ речі, які легко
    # зламати нарізно: (а) `dropped` ВИВОДИТЬСЯ, а не лічиться на місцях відкидання —
    # тих шість, вони ростуть, і будь-який перелік старів би лише в бік ЗАНИЖЕННЯ,
    # тобто зведення тихо казало б «усе гаразд»; (б) пріоритет станів.
    describe "Summary [UI.16 — одиниця броадкасту]" do
      def summary(records:, committed:, statuses: {}, panics: 0)
        described_class::Summary.new(records: records, committed: committed,
                                     statuses: statuses, panics: panics)
      end

      it "виводить `dropped` із різниці, а не з окремого лічильника" do
        expect(summary(records: 12, committed: 9).dropped).to eq(3)
      end

      it "мовчить `:ok` лише коли ВСЕ прийнято і все в гомеостазі" do
        expect(summary(records: 5, committed: 5, statuses: { homeostasis: 5 }).state).to eq(:ok)
      end

      it "кличе `:attention` на будь-якому не-гомеостазному статусі" do
        expect(summary(records: 5, committed: 5, statuses: { homeostasis: 4, stress: 1 }).state).to eq(:attention)
      end

      # ⚠️ `:partial` — про НАШУ втрату, не про стан дерева, тож він мусить бути
      # відрізнюваним від `:attention`, а не зливатись із ним.
      it "кличе `:partial`, коли частина записів не долетіла" do
        expect(summary(records: 5, committed: 4, statuses: { homeostasis: 4 }).state).to eq(:partial)
      end

      it "паніка перебиває і втрату, і статуси" do
        expect(summary(records: 5, committed: 4, statuses: { homeostasis: 3, stress: 1 }, panics: 1).state)
          .to eq(:panic)
      end

      # 🔴 [ARCH.45] Кадри, що лягли з ПЕРШОЇ спроби, на ретраї відкидає вікно повтору. Лічені втратою, вони казали б
      # лісгоспові «−2» про записи, які вже в базі, і ховали б їхні статуси.
      describe "атестований конверт із дублями" do
        let(:relay) { create(:gateway, cluster: cluster) }
        let(:soldier) { create(:tree, did: "SNET-0000AD01", cluster: cluster) }
        let(:soldier_key) { create(:hardware_key, device_uid: soldier.did, aes_key_hex: SecureRandom.hex(16).upcase) }
        let(:envelope_sha) do
          QattEnvelope.record!(envelope: OpenSSL::Random.random_bytes(113), gateway: relay, public_key_hex: "ab" * 32, received_at: Time.current)
        end

        before { ENV["TELEMETRY_CCM_ENABLED"] = "true" } # cleanup: глобальний ENV-snapshot у rails_helper

        def frame(counter, status: 0)
          build_ccm_chunk(did_hex: "0000AD01", key: soldier_key.binary_key, rssi: -70, vcap: 3300, temp: 20,
                          dt: 100, status: status, ttl: 3, fc: counter)
        end

        def unpack(frames)
          described_class.call(frames.join, relay.id, gateway_attested: true, qatt_envelope_sha256: envelope_sha)
        end

        it "ретрай лічить рядки обох спроб — разом зі статусами першої" do
          batch = [ frame(11), frame(12, status: 3 << 5), frame(13) ]
          outage = true
          allow(CcmReplayWindow).to receive(:admit!).and_wrap_original do |admit, **args|
            raise ActiveRecord::ConnectionFailed, "server closed the connection" if outage && args[:frame_counter] == 13

            admit.call(**args)
          end

          expect { unpack(batch) }.to raise_error(ActiveRecord::ConnectionFailed)
          outage = false

          expect(unpack(batch)).to have_attributes(records: 3, committed: 3, dropped: 0, state: :attention,
                                                   statuses: { homeostasis: 2, vm_error: 1 })
        end

        # Дзеркало: дубль, якого цей конверт не клав, лишається непринятим — інакше повтор виглядав би новим флашем.
        it "дубль усередині того самого конверта лишається відкинутим" do
          expect(unpack([ frame(21), frame(21), frame(22) ])).to have_attributes(records: 3, committed: 2, dropped: 1, state: :partial)
        end

        # Названа стеля: без хеша конверта чужих рядків від своїх не відрізнити, тож лічиться лише цей прохід.
        it "непідписаний батч своїх дублів не впізнає — вони лишаються в dropped" do
          described_class.call(frame(31), relay.id)

          expect(described_class.call([ frame(31), frame(32) ].join, relay.id)).to have_attributes(committed: 1, dropped: 1)
        end
      end
    end

    describe "check_z_divergence!" do
      let!(:tree_family) { create(:tree_family) }
      let!(:tree_with_family) do
        t = create(:tree, did: format("SNET-%08X", "0000AC01".to_i(16)), cluster: cluster, tree_family: tree_family)
        t.create_device_calibration! if t.device_calibration.nil?
        t
      end

      it "skips when the Lorenz state is absent" do
        service = described_class.new("", nil)
        attributes = { z_value: nil, lorenz_state_z: nil, bio_status: :homeostasis }

        allow(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).to receive(:increment)
        service.send(:check_z_divergence!, tree_with_family, attributes)
        expect(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).not_to have_received(:increment)
      end

      it "skips when device_bio_status is nil" do
        service = described_class.new("", nil)
        attributes = { z_value: 25.0, lorenz_state_z: 25.0, bio_status: nil }

        allow(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).to receive(:increment)
        service.send(:check_z_divergence!, tree_with_family, attributes)
        expect(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).not_to have_received(:increment)
      end

      it "counts a categorical DCI mismatch when device says homeostasis but server Z is out of band" do
        service = described_class.new("", nil)
        attributes = { z_value: 50.0, lorenz_state_z: 50.0, bio_status: :homeostasis }

        allow(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).to receive(:increment)
        service.send(:check_z_divergence!, tree_with_family, attributes)
        expect(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).to have_received(:increment)
      end

      # ⚖️ [FW.66 нога 1, founder 2026-10-05] Категорійна розбіжність лічиться ОКРЕМО й P0
      # `sn-alert-fraud-detected` не будить: той будив лише чесні дерева з розірваним ланцюгом
      # (`03_04 §7.3`). Мутація: поверни fraud-інкремент у гілку — червоніє цей приклад.
      it "[FW.66] counts a categorical mismatch on its own counter and does not page fraud" do
        allow(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).to receive(:increment)
        allow(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).to receive(:increment)

        described_class.new("", nil).send(:check_z_divergence!, tree_with_family,
                                          { z_value: 50.0, lorenz_state_z: 50.0, bio_status: :homeostasis })

        expect(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).to have_received(:increment).once
        expect(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).not_to have_received(:increment)
      end

      it "does not flag when both device and server agree on healthy" do
        service = described_class.new("", nil)
        attributes = { z_value: 25.0, lorenz_state_z: 25.0, bio_status: :homeostasis }

        allow(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).to receive(:increment)
        service.send(:check_z_divergence!, tree_with_family, attributes)
        expect(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).not_to have_received(:increment)
      end

      it "does not flag when both device and server agree on unhealthy" do
        service = described_class.new("", nil)
        attributes = { z_value: 50.0, lorenz_state_z: 50.0, bio_status: :stress }

        allow(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).to receive(:increment)
        service.send(:check_z_divergence!, tree_with_family, attributes)
        expect(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).not_to have_received(:increment)
      end

      # 🔴 DCI судить тією смугою, якою рахує ПРИСТРІЙ, — заводською 2.0/45.0. Чесний
      # пакет біля її підлоги (z = 3.0) і під її ρ-стелею (z = 42 при 0 °C) — не
      # розбіжність. ⛔ Не судити смугою родини чи кластера: пристрій нею не рахує,
      # тож сервер оголосив би розбіжність на невинному дереві (`03_04 §5.3`).
      it "судить заводською смугою пристрою — чесний пакет біля підлоги не є розбіжністю" do
        # Ліхтар: смуга — саме заводські 2.0/45.0 (`LORENZ_DEFAULT_Z_*_X100`), інакше 3.0 не розрізняє.
        expect(Tree::DEVICE_DEFAULT_LORENZ_BAND).to eq(min: 2.0, max: 45.0)
        attributes = { z_value: 3.0, lorenz_state_z: 3.0, bio_status: :homeostasis }

        allow(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).to receive(:increment)
        described_class.new("", nil).send(:check_z_divergence!, tree_with_family, attributes)
        expect(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).not_to have_received(:increment)
      end

      it "не виписує розбіжності на теплому Z під ρ-стелею заводської смуги" do
        # temp = 0 → ρ = 28: стеля заводської смуги рівно 45, Z = 42 під нею.
        expect(SilkenNet::Attractor.anomaly_ceiling(0.0, Tree::DEVICE_DEFAULT_LORENZ_BAND[:max])).to eq(45.0)
        attributes = { z_value: 42.0, lorenz_state_z: 42.0, bio_status: :homeostasis, temperature_c: 0.0 }

        allow(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).to receive(:increment)
        described_class.new("", nil).send(:check_z_divergence!, tree_with_family, attributes)
        expect(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).not_to have_received(:increment)
      end

      # 🔴 [FW.8] Членство судить СИРИЙ z: ним класифікує прошивка
      # (`BioContract.pack_status_byte`), а `z_value` округлено до 4 знаків. Сире
      # 1.99996 — стрес для пристрою, округлене 2.0 — гомеостаз для сервера; судячи
      # округленим, DCI виписав би фрод чесному пакету на межі.
      it "[FW.8] судить членство СИРИМ z, не округленим" do
        service = described_class.new("", nil)
        attributes = { z_value: 2.0, lorenz_state_z: 1.99996, bio_status: :stress, temperature_c: 0.0 }

        allow(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).to receive(:increment)
        service.send(:check_z_divergence!, tree_with_family, attributes)
        expect(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).not_to have_received(:increment)
      end

      # Дзеркало попереднього: смуга ПРИСТРОЮ лишається дієвою, тож справжня
      # розбіжність (device каже homeostasis нижче ЙОГО ЖЕ порога) і далі ловиться.
      # Без цього приклада фікс не відрізнити від «DCI просто вимкнули».
      it "[FW.8] і далі ловить розбіжність нижче ПРИСТРОЄВОГО порога" do
        service = described_class.new("", nil)
        attributes = { z_value: 1.0, lorenz_state_z: 1.0, bio_status: :homeostasis, cold_start_flag: true }

        allow(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).to receive(:increment)
        service.send(:check_z_divergence!, tree_with_family, attributes)
        expect(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).to have_received(:increment)
      end

      # [ARCH.41] Cold-Start Time Paradox — time-sync recovery fallback.
      # When a warm-start (has history) categorical DCI mismatch is detected,
      # the service tries to re-derive Z from three epoch_day candidates.
      # A match means the Soldier's RTC was stale after VBAT loss, not fraud.
      describe "[ARCH.41] time-sync fallback in check_z_divergence!" do
        let!(:seed_hex) { SecureRandom.hex(32).upcase }
        let!(:recovery_tree) do
          t = create(:tree,
            did: format("SNET-%08X", "0000AC10".to_i(16)),
            cluster: cluster,
            tree_family: tree_family)
          t.create_device_calibration! if t.device_calibration.nil?
          HardwareKey.create!(device_uid: t.did,
            aes_key_hex: SecureRandom.hex(16).upcase,
            lorenz_seed_hex: seed_hex)
          t
        end
        let(:service) { described_class.new("", nil) }

        it "sets time_unsynced_fallback on candidate match" do
          allow(SilkenNet::Attractor).to receive(:calculate_z_from_state).and_return([ 25.0, 0.1, 0.2, 25.0 ])
          allow(SilkenNet::SeedDerivation).to receive(:initial_state).and_return([ 0.5, 0.5, 0.5 ])

          attributes = {
            z_value: 0.5, lorenz_state_z: 0.5, bio_status: :homeostasis,
            cold_start_flag: false,
            temperature_c: 20, acoustic_events: 5, metabolism_s: 60, voltage_mv: 3300
          }

          allow(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).to receive(:increment)
          service.send(:check_z_divergence!, recovery_tree, attributes)

          expect(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).not_to have_received(:increment)
          expect(attributes[:time_unsynced_fallback]).to be(true)
        end

        it "counts a categorical mismatch when no candidate matches" do
          allow(SilkenNet::Attractor).to receive(:calculate_z_from_state).and_return([ 0.5, 0.1, 0.2, 0.5 ])
          allow(SilkenNet::SeedDerivation).to receive(:initial_state).and_return([ 0.1, 0.2, 0.3 ])

          attributes = {
            z_value: 0.5, lorenz_state_z: 0.5, bio_status: :homeostasis,
            cold_start_flag: false,
            temperature_c: 20, acoustic_events: 5, metabolism_s: 60, voltage_mv: 3300
          }

          allow(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).to receive(:increment)
          service.send(:check_z_divergence!, recovery_tree, attributes)

          expect(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).to have_received(:increment)
          expect(attributes[:time_unsynced_fallback]).to be_falsey
        end

        it "skips recovery and counts the mismatch when cold_start_flag is true" do
          allow(SilkenNet::Attractor).to receive(:calculate_z_from_state).and_return([ 25.0, 0.1, 0.2, 25.0 ])
          allow(SilkenNet::SeedDerivation).to receive(:initial_state).and_return([ 0.5, 0.5, 0.5 ])

          attributes = {
            z_value: 0.5, lorenz_state_z: 0.5, bio_status: :homeostasis,
            cold_start_flag: true,
            temperature_c: 20, acoustic_events: 5, metabolism_s: 60, voltage_mv: 3300
          }

          allow(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).to receive(:increment)
          service.send(:check_z_divergence!, recovery_tree, attributes)

          expect(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).to have_received(:increment)
          expect(attributes[:time_unsynced_fallback]).to be_falsey
        end

        it "skips recovery when tree has no hardware_key" do
          no_key_tree = create(:tree,
            did: format("SNET-%08X", "0000AC11".to_i(16)),
            cluster: cluster,
            tree_family: tree_family)
          no_key_tree.create_device_calibration! if no_key_tree.device_calibration.nil?

          attributes = {
            z_value: 0.5, lorenz_state_z: 0.5, bio_status: :homeostasis,
            cold_start_flag: false,
            temperature_c: 20, acoustic_events: 5, metabolism_s: 60, voltage_mv: 3300
          }

          allow(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).to receive(:increment)
          service.send(:check_z_divergence!, no_key_tree, attributes)
          expect(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).to have_received(:increment)
        end
      end

      describe "[ARCH.41] try_time_sync_recovery unit" do
        let!(:seed_hex) { SecureRandom.hex(32).upcase }
        let!(:recovery_tree) do
          t = create(:tree,
            did: format("SNET-%08X", "0000AC20".to_i(16)),
            cluster: cluster,
            tree_family: tree_family)
          t.create_device_calibration! if t.device_calibration.nil?
          HardwareKey.create!(device_uid: t.did,
            aes_key_hex: SecureRandom.hex(16).upcase,
            lorenz_seed_hex: seed_hex)
          t
        end
        let(:service) { described_class.new("", nil) }
        let(:band) { Tree::DEVICE_DEFAULT_LORENZ_BAND }

        it "returns false when tree has no hardware_key" do
          bare_tree = create(:tree, did: format("SNET-%08X", "0000AC21".to_i(16)), cluster: cluster)
          bare_tree.create_device_calibration! if bare_tree.device_calibration.nil?
          attributes = { temperature_c: 20, acoustic_events: 0, metabolism_s: 60, voltage_mv: 3300 }

          expect(service.send(:try_time_sync_recovery, bare_tree, attributes, band, true)).to be(false)
          expect(attributes[:time_unsynced_fallback]).to be_nil
        end

        it "tries exactly three epoch_day candidates" do
          allow(SilkenNet::Attractor).to receive(:calculate_z_from_state).and_return([ 0.5, 0.0, 0.0, 0.5 ])
          attributes = { temperature_c: 20, acoustic_events: 0, metabolism_s: 60, voltage_mv: 3300 }

          allow(SilkenNet::SeedDerivation).to receive(:initial_state).and_return([ 0.1, 0.2, 0.3 ])
          service.send(:try_time_sync_recovery, recovery_tree, attributes, band, true)
          expect(SilkenNet::SeedDerivation).to have_received(:initial_state).exactly(3).times
        end

        it "includes FIRMWARE_RTC_DEFAULT_EPOCH_DAY as one of the candidates" do
          captured = []
          allow(SilkenNet::SeedDerivation).to receive(:initial_state) do |_seed, epoch_day|
            captured << epoch_day
            [ 0.1, 0.2, 0.3 ]
          end
          allow(SilkenNet::Attractor).to receive(:calculate_z_from_state).and_return([ 0.5, 0.0, 0.0, 0.5 ])
          attributes = { temperature_c: 20, acoustic_events: 0, metabolism_s: 60, voltage_mv: 3300 }

          service.send(:try_time_sync_recovery, recovery_tree, attributes, band, true)

          expect(captured).to include(described_class::FIRMWARE_RTC_DEFAULT_EPOCH_DAY)
        end

        it "pins FIRMWARE_RTC_DEFAULT_EPOCH_DAY to the real 2000-01-01 epoch day" do
          # [ARCH.41] Was 10_951 (leap-less firmware approximation
          # artifact); firmware now uses exact civil-days arithmetic
          # (lorenz_seed.h Silken_Days_From_Civil → 10_957), and the recovery
          # candidate must equal Time.utc(2000,1,1).to_i / 86_400.
          expect(described_class::FIRMWARE_RTC_DEFAULT_EPOCH_DAY)
            .to eq(Time.utc(2000, 1, 1).to_i / 86_400)
        end

        it "short-circuits at the first matching candidate" do
          call_count = 0
          allow(SilkenNet::SeedDerivation).to receive(:initial_state).and_return([ 0.5, 0.5, 0.5 ])
          allow(SilkenNet::Attractor).to receive(:calculate_z_from_state) do
            call_count += 1
            [ 25.0, 0.0, 0.0, 25.0 ]
          end
          attributes = { temperature_c: 20, acoustic_events: 0, metabolism_s: 60, voltage_mv: 3300 }

          service.send(:try_time_sync_recovery, recovery_tree, attributes, band, true)

          expect(call_count).to eq(1)
        end
      end

      # [ARCH.41-B] Явний wire-sentinel «час невідомий» (acoustic = 0xFE) —
      # голос самого Солдата, на відміну від recovery-детектива (ARCH.41-A).
      # Нейтралізація ДО DCI: пристрій рахував Лоренц з acoustic=0 (дзеркало
      # Soldier_Acoustic_Wire_Value), сервер мусить так само; alert/stress
      # ланцюги бачать 0, а не фальшиві 254 «події».
      describe "[ARCH.41-B] apply_time_uncertain_sentinel!" do
        let!(:sentinel_tree) do
          t = create(:tree,
            did: format("SNET-%08X", "0000AC30".to_i(16)),
            cluster: cluster,
            tree_family: tree_family)
          t.create_device_calibration! if t.device_calibration.nil?
          t
        end
        let(:service) { described_class.new("", nil) }

        it "neutralizes 0xFE to zero and flags time_unsynced_fallback" do
          attributes = { acoustic_events: 0xFE }

          service.send(:apply_time_uncertain_sentinel!, sentinel_tree, attributes, "0000AC30")

          expect(attributes[:acoustic_events]).to eq(0)
          expect(attributes[:time_unsynced_fallback]).to be(true)
        end

        it "leaves real acoustic counts untouched (incl. FW.22 saturation 255 and clamped 253)" do
          [ 0, 42, 0xFD, 0xFF ].each do |real_count|
            attributes = { acoustic_events: real_count }
            service.send(:apply_time_uncertain_sentinel!, sentinel_tree, attributes, "0000AC30")

            expect(attributes[:acoustic_events]).to eq(real_count)
            expect(attributes[:time_unsynced_fallback]).to be_nil
          end
        end
      end
    end


    describe "multiple chunks in batch" do
      let(:did_hex2) { "0000ABCE" }
      let(:extracted_did2) { format("SNET-%08X", did_hex2.to_i(16)) }
      let!(:tree2) do
        t = create(:tree, did: extracted_did2)
        t.create_device_calibration! if t.device_calibration.nil?
        HardwareKey.create!(device_uid: t.did, aes_key_hex: SecureRandom.hex(16).upcase, lorenz_seed_hex: SecureRandom.hex(32).upcase)
        t
      end

      it "processes multiple valid chunks in a single batch" do
        chunk1 = build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3)
        chunk2 = build_chunk(did_hex2, -80, 4000, 20, 3, 150, 0, 3)
        batch = chunk1 + chunk2

        expect { described_class.call(batch) }.to change(TelemetryLog, :count).by(2)
      end

      it "skips invalid chunks while processing valid ones" do
        valid_chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3)
        invalid_chunk = build_chunk("FFFFFFFF", -70, 3500, 25, 5, 100, 0, 3) # unknown DID
        batch = valid_chunk + invalid_chunk

        expect { described_class.call(batch) }.to change(TelemetryLog, :count).by(1)
      end

      it "tolerates a truncated trailing chunk without raising [TEST.2 regression]" do
        # Обрізана передача: валідний 21-байтний chunk + 2-байтовий хвіст.
        # Хвіст мусить відпасти ще на нарізці: format("SNET-%08X", nil) у
        # preload_trees падає TypeError, а то вже поза ізоляцією чанка.
        valid_chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3)
        batch = valid_chunk + "\xAB\xCD".b

        expect { described_class.call(batch) }.to change(TelemetryLog, :count).by(1)
      end
    end

    describe "RSSI inversion" do
      it "correctly inverts RSSI from unsigned to negative" do
        # RSSI -70 → stored as 70 (unsigned) in packet → read back as -70
        chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3)

        described_class.call(chunk)
        log = TelemetryLog.last
        expect(log.rssi).to eq(-70)
      end

      it "correctly handles RSSI -128 (worst signal)" do
        chunk = build_chunk(did_hex, -128, 3500, 25, 5, 100, 0, 3)

        described_class.call(chunk)
        log = TelemetryLog.last
        expect(log.rssi).to eq(-128)
      end
    end

    describe "growth_points extraction from status_byte" do
      it "extracts growth_points from lower 5 bits with 2x backend upscale" do
        # [FW.29-PACK] status_byte = 0b000_10101 = 21 → bio_status=homeostasis(0),
        # wire growth=21 → stored growth_points = 21 * 2 = 42 (preserves tokenomic invariant)
        chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 21, 3)

        described_class.call(chunk)
        log = TelemetryLog.last
        expect(log.growth_points).to eq(42)
        expect(log.bio_status).to eq("homeostasis")
      end

      it "extracts max growth_points (62) correctly" do
        # [FW.29-PACK] status_byte = 0b000_11111 = 31 (max 5-bit) → stored = 62
        chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 31, 3)

        described_class.call(chunk)
        log = TelemetryLog.last
        expect(log.growth_points).to eq(62)
      end

      it "extracts both status and growth_points from combined byte" do
        # [FW.29-PACK] status_byte = 0b001_00101 = 37 → bio_status=stress(1),
        # wire growth=5 → stored = 10
        chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 37, 3)

        described_class.call(chunk)
        log = TelemetryLog.last
        expect(log.growth_points).to eq(10)
        expect(log.bio_status).to eq("stress")
      end

      it "anomaly (status=2) survives PANIC_FLAG_BIT mask without being demoted to homeostasis" do
        # [FW.29-PACK regression]: pre-fix, anomaly was packed as `(2<<6)|gp = 0x80|gp`,
        # then masked by `& 0x7F` in firmware → bit 7 cleared → backend read homeostasis(0).
        # After FW.29-PACK: anomaly is `(2<<5)|gp = 0x40|gp`, bit 7 already 0,
        # mask is a no-op, backend reads anomaly(2) correctly.
        chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 0b010_00000, 3)
        described_class.call(chunk)
        log = TelemetryLog.last
        expect(log.bio_status).to eq("anomaly")
      end

      it "vm_error (status=3) survives PANIC_FLAG_BIT mask without being demoted to stress" do
        # [FW.29-PACK regression]: legacy BIO_STATUS_VM_ERROR = 0xFF, masked to 0x7F.
        # Pre-fix decoding: `0x7F >> 6 = 1` (stress) — silent status-3 demotion.
        # Post-fix: `(0x7F >> 5) & 0x03 = 3` (vm_error).
        chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 0x7F, 3)
        described_class.call(chunk)
        log = TelemetryLog.last
        expect(log.bio_status).to eq("vm_error")
        # [FW.29] Emission gate: vm_error не карбує — раніше
        # legacy VM_ERROR (0xFF→0x7F) приносив (0x7F & 0x1F) * 2 = 62 бали
        # за КОЖЕН error-пакет. Тепер gp = 0 для anomaly/vm_error.
        expect(log.growth_points).to eq(0)
      end

      # [FW.29] Emission eligibility gate — канон 04_01/05_02:
      # емісія лише для homeostasis/stress; anomaly зупиняє, vm_error'у не віримо.
      describe "emission eligibility gate (anomaly/vm_error → growth_points 0)" do
        it "zeroes growth_points for anomaly even when wire gp bits are non-zero (bit-flip defense)" do
          # status_byte = 0b010_01010 = anomaly(2) + wire gp=10 (зловмисний/бітфліп)
          chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 0b010_01010, 3)
          described_class.call(chunk)
          log = TelemetryLog.last
          expect(log.bio_status).to eq("anomaly")
          expect(log.growth_points).to eq(0)
        end

        it "zeroes growth_points for firmware VM_ERROR wire byte 0x60 (vm_error, gp=0)" do
          # Firmware BIO_STATUS_VM_ERROR = 0x60: [0|11|00000]
          chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 0x60, 3)
          described_class.call(chunk)
          log = TelemetryLog.last
          expect(log.bio_status).to eq("vm_error")
          expect(log.growth_points).to eq(0)
        end

        it "keeps stress emission intact (wire gp=1 → stored 2)" do
          # stress видає мінімальну емісію виживання — гейт її НЕ зрізає
          chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 0b001_00001, 3)
          described_class.call(chunk)
          log = TelemetryLog.last
          expect(log.bio_status).to eq("stress")
          expect(log.growth_points).to eq(2)
        end
      end
    end
  end

  # [SEC.11] Per-tree dispatch between legacy DID-as-seed and the
  # [SEC.11] K_seed-derived initial-state path is the SOLE attractor
  # entry-point. Every Tree must have a provisioned HardwareKey with
  # `lorenz_seed_hex`; missing seeds raise MissingLorenzSeedError.
  describe "Lorenz seed provenance [SEC.11]" do
    before do
      # Allow the real attractor for these scenarios so we can observe
      # the call signature and persisted trajectory tail.
      allow(SilkenNet::Attractor).to receive(:calculate_z_from_state).and_call_original
    end

    it "raises MissingLorenzSeedError when a tree has no HardwareKey" do
      hardware_key.destroy!
      chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3)

      expect { described_class.call(chunk) }
        .to raise_error(TelemetryUnpackerService::MissingLorenzSeedError, /no provisioned K_seed/)
    end

    it "persists trajectory tail and marks cold_start_flag on the first packet" do
      chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3)

      described_class.call(chunk)

      log = TelemetryLog.last
      expect(log.cold_start_flag).to be(true)
      expect(log.lorenz_state_x).to be_a(Float).and be_finite
      expect(log.lorenz_state_y).to be_a(Float).and be_finite
      expect(log.lorenz_state_z).to be_a(Float).and be_finite
    end

    it "chains continuation from the previous TelemetryLog tail (cold_start_flag=false)" do
      # First packet — cold start, persists a tail.
      described_class.call(build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3))
      first_tail = TelemetryLog.last.slice(:lorenz_state_x, :lorenz_state_y, :lorenz_state_z)

      # Second packet — should chain from first_tail.
      described_class.call(build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3))
      second = TelemetryLog.last
      expect(second.cold_start_flag).to be(false)

      # Verify chaining: server Z must equal calculate_z_from_state(first_tail, ...)
      expected = SilkenNet::Attractor.calculate_z_from_state(
        first_tail["lorenz_state_x"], first_tail["lorenz_state_y"],
        first_tail["lorenz_state_z"], 25.0, 5, 100, 3500
      )
      expect(second.z_value).to eq(expected.first)
    end

    # [PERF.1] Двокроковий пошук хвоста: обмежене вікно — це ПРУНІНГ, а не поріг
    # тиші. Дерево, що мовчало довше за вікно, мусить лишитись ТЕПЛИМ — прошивка
    # вирішує cold-start за маркером RTC (`DR19 == LORENZ_STATE_MAGIC`), не за
    # годинником сервера, тож серверна межа розсинхронізувала б їх однобічно
    # (канон `03_04 §2.1`: cold-derive належить дереву БЕЗ історії).
    # Мутація: прибери фолбек `|| lorenz_tail_row(scope)` — приклад червоніє
    # і на `cold_start_flag`, і на z_value (той стає re-derive, не продовженням).
    it "chains warm from a tail older than the fast window" do
      described_class.call(build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3))
      first = TelemetryLog.order(:id).last
      first_tail = first.slice(:lorenz_state_x, :lorenz_state_y, :lorenz_state_z)

      # Відсуваємо хвіст за межу швидкого вікна (update_columns — повз seal-guard
      # і повз AR-колбеки; PostgreSQL сам переносить рядок між партиціями).
      stale_at = described_class::LORENZ_TAIL_FAST_WINDOW.ago - 1.day
      first.update_columns(created_at: stale_at)
      expect(TelemetryLog.where(created_at: described_class::LORENZ_TAIL_FAST_WINDOW.ago..).count)
        .to eq(0) # інакше приклад вакуумний: хвіст лишився б у швидкому вікні

      described_class.call(build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3))
      second = TelemetryLog.where.not(id: first.id).order(:id).last

      expect(second.cold_start_flag).to be(false)
      expected = SilkenNet::Attractor.calculate_z_from_state(
        first_tail["lorenz_state_x"], first_tail["lorenz_state_y"],
        first_tail["lorenz_state_z"], 25.0, 5, 100, 3500
      )
      expect(second.z_value).to eq(expected.first)
    end
  end

  # [SEC.10] Frame Counter anti-replay для panic packets. Сторожовий пес
  # панічного каналу — атомарна unique-вставка nonce у Postgres (SEC.39); replay повторює той
  # самий counter, ми його рубаємо у логах ДО створення TelemetryLog.
  describe "panic frame counter anti-replay [SEC.10]" do
    # build_panic_chunk is provided by TelemetryChunkHelper
    # (spec/support/telemetry_chunk_helper.rb).

    before do
      Rails.cache.clear
      allow(SilkenNet::Metrics::PANIC_REPLAY_REJECTED_TOTAL).to receive(:increment)
    end

    it "accepts a fresh panic packet (counter=42) and creates a log" do
      chunk = build_panic_chunk(did_hex, 42)
      expect { described_class.call(chunk) }.to change(TelemetryLog, :count).by(1)
      expect(SilkenNet::Metrics::PANIC_REPLAY_REJECTED_TOTAL).not_to have_received(:increment)
      # [FW.29] PanicFlag персиститься — панічний рядок queryable,
      # relayed_via_mesh? знає стартовий TTL (PANIC_TTL=5)
      expect(TelemetryLog.last.panic).to be(true)
    end

    it "rejects a replayed panic packet (same counter twice)" do
      chunk = build_panic_chunk(did_hex, 42)

      expect { described_class.call(chunk) }.to change(TelemetryLog, :count).by(1)
      # Replay — exact same chunk, same counter
      expect { described_class.call(chunk) }.not_to change(TelemetryLog, :count)
      expect(SilkenNet::Metrics::PANIC_REPLAY_REJECTED_TOTAL).to have_received(:increment).once
    end

    it "accepts two panic packets with different counters from same DID" do
      expect { described_class.call(build_panic_chunk(did_hex, 100)) }
        .to change(TelemetryLog, :count).by(1)
      expect { described_class.call(build_panic_chunk(did_hex, 101)) }
        .to change(TelemetryLog, :count).by(1)
      expect(SilkenNet::Metrics::PANIC_REPLAY_REJECTED_TOTAL).not_to have_received(:increment)
    end

    it "accepts same counter from different DIDs (nonce key includes DID)" do
      other_did_hex = "0000BEEF"
      other_extracted = format("SNET-%08X", other_did_hex.to_i(16))
      create(:tree, did: other_extracted)
      HardwareKey.create!(
        device_uid: other_extracted,
        aes_key_hex: SecureRandom.hex(16).upcase,
        lorenz_seed_hex: SecureRandom.hex(32).upcase
      )

      expect { described_class.call(build_panic_chunk(did_hex, 42)) }
        .to change(TelemetryLog, :count).by(1)
      expect { described_class.call(build_panic_chunk(other_did_hex, 42)) }
        .to change(TelemetryLog, :count).by(1)
    end

    it "skips replay check for non-panic packets (PANIC_FLAG_BIT = 0)" do
      # Normal packet, no panic flag, counter byte position = 0
      chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3)
      expect { described_class.call(chunk) }.to change(TelemetryLog, :count).by(1)
      # Same chunk twice — no SEC.10 check on non-panic packets, both pass
      expect { described_class.call(chunk) }.to change(TelemetryLog, :count).by(1)
    end

    it "skips replay check when panic flag set but counter==0 (legacy firmware)" do
      # Pre-SEC.10 firmware емітить panic-flag без counter → counter=0.
      # Ми не блокуємо, бо counter=0 == "no anti-replay protection available";
      # rate-limit на AlertDispatchService рівні все ще працює.
      chunk1 = build_panic_chunk(did_hex, 0)
      chunk2 = build_panic_chunk(did_hex, 0)
      expect { described_class.call(chunk1) }.to change(TelemetryLog, :count).by(1)
      expect { described_class.call(chunk2) }.to change(TelemetryLog, :count).by(1)
      expect(SilkenNet::Metrics::PANIC_REPLAY_REJECTED_TOTAL).not_to have_received(:increment)
    end

    it "preserves firmware_id alongside counter in PAD (FW.22 + SEC.10 coexistence)" do
      # bytes 12..13 = firmware_id, bytes 14..15 = panic_counter.
      # Перевіряємо, що обидва правильно розпарсилися.
      chunk = build_panic_chunk(did_hex, 7, firmware_id: 0x0042)
      described_class.call(chunk)
      log = TelemetryLog.last
      expect(log.firmware_version_id).to eq(0x0042)
    end

    it "stores the nonce in Postgres with TTL ≈ 25 hours (replay window guard) [SEC.39]" do
      freeze_time do
        described_class.call(build_panic_chunk(did_hex, 42))

        nonce = ReplayNonce.find_by!(scope: TelemetryUnpackerService::PANIC_NONCE_SCOPE, digest: "#{extracted_did}:42")
        expect(nonce.expires_at).to be_within(1.second).of(TelemetryUnpackerService::PANIC_NONCE_TTL.from_now)
      end
    end

    # 🔴 [SEC.39, ⚖️ founder 2026-10-24] Збій сховища ≠ повтор: доти failsafe Solid Cache давав
    # `false`, метод читав це як replay, і алерт кликав на «атаку». Тепер — гучна втрата кадру
    # в лозі чанка, без лічильника повторів.
    it "treats a nonce-store failure as a loud chunk loss, not as a replay" do
      allow(ReplayNonce).to receive(:claim!).and_raise(ActiveRecord::StatementTimeout)
      allow(Rails.logger).to receive(:error)

      expect { described_class.call(build_panic_chunk(did_hex, 42)) }.not_to change(TelemetryLog, :count)
      expect(SilkenNet::Metrics::PANIC_REPLAY_REJECTED_TOTAL).not_to have_received(:increment)
      expect(Rails.logger).to have_received(:error).with(/Telemetry Error/)
    end
  end

  # [ARCH.102] Panic-кадр не є рядком виміру: пристрій шле його з Фази 2, ДО кроку
  # Лоренца Фази 3. Тож сервер (а) пише сенсори NULL, а не legacy-нулі кадру,
  # (б) не крокує Лоренц і не персистить хвіст, (в) не судить DCI. Обидва приклади
  # розрізняють стару поведінку: на дефолтному стабі (z = 0.5, поза смугою) старий
  # шлях інкрементував fraud на cold-start, а різні хвости виказують, з якого стану
  # стартує кадр ПІСЛЯ паніки.
  describe "[ARCH.102] panic-рядок не є рядком виміру" do
    before { Rails.cache.clear }

    # форма реального кадру Trigger_Emergency_LoRa_TX: vcap/temp/dt = 0, acoustic = 0xFF
    let(:real_panic_chunk) { build_panic_chunk(did_hex, 42, voltage: 0, temp: 0, metabolism: 0) }

    it "пише сенсори NULL, не крокує Лоренц і не судить DCI" do
      allow(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).to receive(:increment)
      allow(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).to receive(:increment)

      described_class.call(real_panic_chunk)

      row = TelemetryLog.where(panic: true).sole
      expect(row.attributes.values_at("voltage_mv", "temperature_c", "metabolism_s", "acoustic_events",
                                      "z_value", "lorenz_state_x", "lorenz_state_y", "lorenz_state_z")).to all(be_nil)
      expect(SilkenNet::Attractor).not_to have_received(:calculate_z_from_state)
      expect(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).not_to have_received(:increment)
      expect(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).not_to have_received(:increment)
    end

    it "кадр ПІСЛЯ паніки стартує з хвоста ДО неї — ланцюги не розходяться" do
      tails = [ [ 0.1, 0.2, 0.3 ], [ 7.0, 8.0, 9.0 ], [ 1.0, 2.0, 3.0 ] ]
      starts = []
      allow(SilkenNet::Attractor).to receive(:calculate_z_from_state) do |x0, y0, z0, *|
        starts << [ x0, y0, z0 ]
        [ 20.0, *tails[starts.size - 1] ]
      end
      normal = build_chunk(did_hex, -70, 3500, 22, 5, 100, 10, 3)

      described_class.call(normal)
      described_class.call(real_panic_chunk)
      described_class.call(normal)

      expect(starts.size).to eq(2)
      # [FW.66] Хвіст ДО паніки — у тій формі, в якій його персистять: float32, як RTC Солдата.
      expect(starts.last).to eq(SilkenNet::Attractor.as_rtc_state([ 0.1, 0.2, 0.3 ]))
    end
  end

  # [FW.66] VM_ERROR-кадр: Фаза 3 на пристрої впала — Лоренц не порахований, RTC не переписано,
  # статусу з z немає. Тож, як і на паніці, сервер не крокує, не персистить хвіст і не судить DCI.
  # Доти судив: `vm_error` ≠ homeostasis, а серверний z майже завжди в смузі, тож майже кожен
  # VM_ERROR ставав P0 «fraud» на софт-збої прошивки (SLASH-1 читає його як firmware_fault).
  # Стаб — z у смузі (20.0): на дефолтному 0.5 (поза смугою) старий шлях теж мовчав би.
  describe "[FW.66] VM_ERROR-кадр не крокує Лоренц і не судить DCI" do
    before { Rails.cache.clear }

    let(:vm_error_chunk) { build_chunk(did_hex, -70, 3500, 22, 5, 100, 0x60, 3) }

    it "не кличе fraud і не пише хвоста" do
      allow(SilkenNet::Attractor).to receive(:calculate_z_from_state).and_return([ 20.0, 1.0, 2.0, 20.0 ])
      allow(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).to receive(:increment)
      allow(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).to receive(:increment)

      described_class.call(vm_error_chunk)

      row = TelemetryLog.where(bio_status: :vm_error).sole
      expect(row.attributes.values_at("z_value", "lorenz_state_x", "lorenz_state_y", "lorenz_state_z")).to all(be_nil)
      expect(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).not_to have_received(:increment)
      expect(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).not_to have_received(:increment)
    end

    it "кадр ПІСЛЯ VM_ERROR стартує з хвоста ДО нього" do
      tails = [ [ 0.1, 0.2, 0.3 ], [ 7.0, 8.0, 9.0 ], [ 1.0, 2.0, 3.0 ] ]
      starts = []
      allow(SilkenNet::Attractor).to receive(:calculate_z_from_state) do |x0, y0, z0, *|
        starts << [ x0, y0, z0 ]
        [ 20.0, *tails[starts.size - 1] ]
      end
      normal = build_chunk(did_hex, -70, 3500, 22, 5, 100, 10, 3)

      described_class.call(normal)
      described_class.call(vm_error_chunk)
      described_class.call(normal)

      expect(starts.size).to eq(2)
      expect(starts.last).to eq(SilkenNet::Attractor.as_rtc_state([ 0.1, 0.2, 0.3 ]))
    end
  end

  describe "#previous_lorenz_state_for [SEC.11]" do
    it "returns nil when the last Lorenz state row has a non-finite coordinate" do
      # Build a telemetry log with NaN in z to simulate corruption on disk.
      log = create(:telemetry_log, tree: tree, lorenz_state_x: 0.1, lorenz_state_y: 0.2,
                                   lorenz_state_z: Float::NAN, voltage_mv: 3500, temperature_c: 20)
      service = described_class.new("ignored")
      expect(service.send(:previous_lorenz_state_for, tree.reload)).to be_nil
      log.destroy
    end
  end

  describe "OTA firmware mismatch detection" do
    it "is a no-op when the tree is mid-OTA (fw_downloading/verifying/flashing)" do
      tree.update!(firmware_update_status: :fw_downloading)
      chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3)

      service = described_class.new(chunk)
      reported = 99_999  # Differs from latest, but tree state blocks the flip.
      allow(service).to receive(:latest_tree_firmware_id).and_return(42)

      expect { service.send(:check_firmware_mismatch!, tree.reload, reported) }
        .not_to change { tree.reload.firmware_update_status }
    end
  end

  # [FW.2 wire-rev2.1] AES-128-CCM 31-byte chunk path, gated on
  # TELEMETRY_CCM_ENABLED=true. Wire format produced by Queen after
  # receiving a 30B CCM packet on LoRa:
  #
  #   [DID:4][RSSI:1][gossip_ts_lsb:1][FrameCounter:3 BE][ciphertext:14][MIC:8]
  #
  # Defaults stay on the 21B ECB path until firmware ships CCM emission.
  describe "FW.2 CCM path [TELEMETRY_CCM_ENABLED=true]" do
    let(:lora_key_hex) { SecureRandom.hex(16).upcase }
    let(:lora_key_bin) { [ lora_key_hex ].pack("H*") }

    before do
      # Re-provision the tree's HardwareKey with a Tree-shape AES-128 key
      # so binary_key returns exactly 16 bytes (matches firmware HKDF output).
      hardware_key.update!(aes_key_hex: lora_key_hex)
      Rails.cache.clear
      ENV["TELEMETRY_CCM_ENABLED"] = "true" # cleanup: глобальний ENV-snapshot у rails_helper
      allow(SilkenNet::Metrics::TELEMETRY_CCM_DECRYPT_OK_TOTAL).to receive(:increment)
      allow(SilkenNet::Metrics::TELEMETRY_CCM_MIC_FAIL_TOTAL).to receive(:increment)
      allow(SilkenNet::Metrics::TELEMETRY_CCM_FC_REPLAY_REJECTED_TOTAL).to receive(:increment)
    end

    # Thin wrapper around TelemetryChunkHelper#build_ccm_chunk that
    # fills in the two values shared across every example in this block
    # (`did_hex` and the tree's LoRa AES-128 key) — keeps the call-site
    # ergonomics from when this helper lived inline.
    def build_ccm_chunk(did_hex_arg: did_hex, key: lora_key_bin, **kwargs)
      super(did_hex: did_hex_arg, key: key, **kwargs)
    end

    it "decrypts a CCM chunk (air+1) and creates a telemetry log" do
      chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                              dt: 100, status: 0, ttl: 3, fc: 42)

      expect { described_class.call(chunk) }.to change(TelemetryLog, :count).by(1)

      log = TelemetryLog.last
      expect(log.tree).to eq(tree)
      expect(log.voltage_mv).to eq(3500)
      expect(log.temperature_c).to eq(25.0)
      # [FW.66 · wire-rev2.2] акустики CCM-кадр не везе — NULL, не виміряний нуль
      expect(log.acoustic_events).to be_nil
      expect(log.metabolism_s).to eq(100)
      expect(log.rssi).to eq(-70)
      expect(log.mesh_ttl).to eq(3)
      expect(SilkenNet::Metrics::TELEMETRY_CCM_DECRYPT_OK_TOTAL).to have_received(:increment)
      expect(SilkenNet::Metrics::TELEMETRY_CCM_MIC_FAIL_TOTAL).not_to have_received(:increment)
    end

    it "persists the PanicFlag from the CCM status byte" do
      # [FW.29] Soldier_Build_CCM_LoRa_Packet кладе той самий StatusByte
      # у CCM-плейн — біт 7 (0x80) мусить доїхати до telemetry_logs.panic.
      normal = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                               dt: 100, status: 0, ttl: 3, fc: 44)
      panic  = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                               dt: 100, status: 0x80, ttl: 5, fc: 45)

      described_class.call(normal)
      expect(TelemetryLog.last.panic).to be(false)

      described_class.call(panic)
      expect(TelemetryLog.last.panic).to be(true)
    end

    # ⚖️ [FW.66 (Б) · S8b] Вхід формули балів — у рядок і лист v2: ратчет знищує сесійний ключ, тож із
    # raw_record його потім не розшифрує ніхто. Паніка шле в тих байтах літерал 0 — це NULL, не вимір.
    it "persists the decrypted EMA input of a measured frame and NULL for a panic frame [S8b]" do
      described_class.call(build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25, dt: 100, status: 0, ttl: 3, fc: 48, ema: 3600))
      expect(TelemetryLog.last.ema_delta_t_s).to eq(3600)

      described_class.call(build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25, dt: 100, status: 0x80, ttl: 5, fc: 49, ema: 0))
      expect(TelemetryLog.last.ema_delta_t_s).to be_nil
    end

    # ⚖️ [FW.49 · «(а)»] Слід коми: сирий сентинел при відомому часі (diag `time_uncertain` = 0) і ВИМІРЯНІЙ
    # EMA; відлік — від попереднього прийому дерева, не від сусіда в конверті.
    describe "[FW.49] coma trace" do
      let(:metric) { SilkenNet::Metrics::TELEMETRY_COMA_TRACE_GAP }
      let(:now) { Time.utc(2026, 12, 15, 12, 0, 0) }

      before do
        allow(metric).to receive(:observe)
        tree.update_column(:last_seen_at, now - 7200)
      end

      def coma_frame(fc:, dt: 0, ema: 3600, status: 0, **kwargs)
        build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25, dt: dt, status: status, ttl: 3, fc: fc, ema: ema, **kwargs)
      end

      def call_at(batch) = travel_to(now) { described_class.call(batch) }

      it "measures from the PREVIOUS reception, even behind a same-tree neighbour in the envelope" do
        call_at(coma_frame(fc: 60, dt: 3600) + coma_frame(fc: 61))

        expect(metric).to have_received(:observe).with(be_within(1).of(7200)).once
      end

      # Мітки дерева гістограма не має, тож вузол називає ЛИШЕ лог — а прод пише від warn, і Cloud Logging нижчого
      # не приймає (06_03 §3.2): на info слід коми не мав би адреси.
      it "names the node at a level production actually writes" do
        allow(Rails.logger).to receive(:warn)

        call_at(coma_frame(fc: 60))

        expect(Rails.logger).to have_received(:warn).with(a_string_including("[FW.49]", tree.did))
      end

      # [ARCH.59 · сестра ліку 2] Від прийому до прийому: обробка годиною пізніше не додає години до сліду.
      it "measures the gap to THIS envelope's reception, not to its processing" do
        travel_to(now + 3600) do
          described_class.call(coma_frame(fc: 60, dt: 3600) + coma_frame(fc: 61), nil, received_at: now)
        end

        expect(metric).to have_received(:observe).with(be_within(1).of(7200)).once
      end

      it "does not observe a zero gap — a retry of the same reception, not a coma" do
        tree.update_column(:last_seen_at, now)

        travel_to(now + 60) { described_class.call(coma_frame(fc: 60), nil, received_at: now) }

        expect(metric).not_to have_received(:observe)
      end

      it "stays silent when the time is unknown (diag time_uncertain)" do
        call_at(coma_frame(fc: 60, diag: described_class::CCM_DIAG_TIME_UNCERTAIN_BIT))

        expect(metric).not_to have_received(:observe)
      end

      it "stays silent on a measured delta_t" do
        call_at(coma_frame(fc: 60, dt: 3600))

        expect(metric).not_to have_received(:observe)
      end

      it "stays silent on a SILENCE-1 pulse — the sentinel in BOTH fields" do
        call_at(coma_frame(fc: 60, ema: 0))

        expect(metric).not_to have_received(:observe)
      end

      it "stays silent on a panic frame — neutralisation leaves its delta_t and EMA NULL" do
        call_at(coma_frame(fc: 60, status: 0x80))

        expect(metric).not_to have_received(:observe)
      end

      it "stays silent on the tree's first reception" do
        tree.update_column(:last_seen_at, nil)

        call_at(coma_frame(fc: 60))

        expect(metric).not_to have_received(:observe)
      end
    end

    it "writes a CCM row with voltage NULL on the ADC-failure zero, keeping the other fields [FW.50]" do
      described_class.call(build_ccm_chunk(rssi: -70, vcap: 0, temp: 25,
                                           dt: 100, status: 0, ttl: 3, fc: 47))
      log = TelemetryLog.last
      expect(log.voltage_mv).to be_nil
      expect([ log.temperature_c, log.metabolism_s ]).to eq([ 25.0, 100 ])
    end

    # [ARCH.102] CCM-паніка несе ті самі legacy-нулі (Pack_CCM_Panic_Payload: vcap/temp/dt = 0;
    # байт 11 — SEC.20-звіт, wire-rev2.2), тож і тут — NULL, без кроку Лоренца, без DCI.
    # [FW.50 · FW.66 (Б)] Сентинел температури розпізнається ДО межі `SAFE_TEMP_RANGE`: інакше
    # межа відкинула б кадр разом з усіма вимірами й полічила fraud. dt/ema = 0 — pulse, щоб
    # метаболічна звірка мовчала чесно, а предметом лишалась температура.
    it "writes a CCM row with temperature NULL on the ADC-failure sentinel instead of rejecting the frame [FW.50]" do
      allow(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).to receive(:increment)
      chunk = build_ccm_chunk(rssi: -70, vcap: 3300, temp: described_class::CCM_TEMP_UNMEASURED_C,
                              dt: 0, ema: 0, status: 0, ttl: 3, fc: 49)

      expect { described_class.call(chunk) }.to change(TelemetryLog, :count).by(1)
      expect(TelemetryLog.last.temperature_c).to be_nil
      expect(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).not_to have_received(:increment)
    end

    # CCM-кадр уже пройшов MIC, тож гаряче в ньому не може бути сміттям (дзеркало ECB-прикладів вище).
    it "raises fire_detected from an authenticated frame at the hot edge, with no fraud count" do
      allow(AlertDispatchService).to receive(:analyze_and_trigger!).and_call_original
      allow(EmergencyResponseService).to receive(:call)
      allow(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).to receive(:increment)

      expect { described_class.call(build_ccm_chunk(rssi: -70, vcap: 3300, temp: 95, dt: 0, ema: 0, status: 0, ttl: 3, fc: 50)) }
        .to change(TelemetryLog, :count).by(1)
        .and change { tree.ews_alerts.alert_type_fire_detected.count }.by(1)

      expect(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).not_to have_received(:increment)
    end

    # Сентинел живе обабіч дроту, а розходження тихе — бекенд відкинув би кадр як шум. Тож
    # рівність пінимо читанням заголовка прошивки, а не двома коментарями.
    it "mirrors ADC_TEMP_UNMEASURED_C from firmware/common/adc_convert.h" do
      header = Rails.root.join("firmware/common/adc_convert.h").read
      expect(header[/#define ADC_TEMP_UNMEASURED_C\s+\((-?\d+)\)/, 1]&.to_i).to eq(described_class::CCM_TEMP_UNMEASURED_C)
    end

    it "writes a CCM panic row as NULL sensors with no Lorenz step and no DCI verdict [ARCH.102]" do
      allow(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).to receive(:increment)
      allow(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).to receive(:increment)

      described_class.call(build_ccm_chunk(rssi: -70, vcap: 0, temp: 0,
                                           dt: 0, status: 0x80, ttl: 5, fc: 46))

      row = TelemetryLog.where(panic: true).sole
      expect(row.attributes.values_at("voltage_mv", "temperature_c", "metabolism_s", "acoustic_events",
                                      "z_value", "lorenz_state_x", "lorenz_state_y", "lorenz_state_z")).to all(be_nil)
      expect(SilkenNet::Attractor).not_to have_received(:calculate_z_from_state)
      expect(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).not_to have_received(:increment)
      expect(SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL).not_to have_received(:increment)
    end

    # 🔴 [SILENCE-1] Бекенд-половина pulse'у. Кадр «я тут, але нічого не міряв» —
    # це НЕ новий формат: той самий 30B CCM-кадр із `delta_t = DELTA_T_UNKNOWN_S`
    # (ARCH.102), тож регістр оголошений парою `status = 0, GP = 0`, якої в
    # виміряного гомеостазу не буває (той починається з `GP_HOMEO_MIN`).
    # Пін тримає ОБИДВІ половини одразу, бо порізно кожна проходить хибно:
    #   (а) живість штампується — інакше pulse не розвʼязує конфаунд «мовчазне
    #       здоровʼя ↔ мертвий вузол», задля якого існує (`06_08 §1.3`);
    #   (б) балів НЕ нараховує — інакше вузол отримував би гроші за відмову
    #       міряти, тобто рівно те, що вже коштувало нам `BASELINE_DELTA_T_S`.
    # 🔴 ТРЕТЯ половина, додана 2026-09-06 після прямого виміру: пін тримав ЖИВІСТЬ і
    # БАЛИ, а мовчання fraud-каналу не міряв — і саме там сидів дефект. Структурний
    # `check_metabolic_divergence!` читав оголошену пару `status = 0, GP = 0` як
    # порушення смуги, тобто цей самий кадр щоразу інкрементував
    # `TELEMETRY_FRAUD_DETECTED_TOTAL`. Пін був зелений на прикладі, який його описує —
    # рівно клас «гейт, що НЕ БІГ по своїй третій осі».
    # ⊕ 2026-10-11 [FW.66 (Б)]: CCM-шлях `check_metabolic_divergence!` більше не кличе — бали й
    # відповідність судить `ccm_growth_points`, тож третя половина тепер міряє МОВЧАННЯ лічильника
    # відповідності; fraud-мовчання лишається, але на цьому шляху воно зелене за побудовою.
    it "pulse (метаболізм не виміряно) штампує живість, НЕ дає балів і НЕ кричить ні fraud, ні розбіжність [SILENCE-1 / ARCH.102]" do
      tree.update_columns(last_seen_at: 30.hours.ago)
      allow(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).to receive(:increment)
      allow(SilkenNet::Metrics::GP_CONFORMANCE_MISMATCH_TOTAL).to receive(:increment)

      chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                              dt: 0, ema: 0, status: 0, ttl: 3, fc: 77)

      expect { described_class.call(chunk) }.to change(TelemetryLog, :count).by(1)

      expect(TelemetryLog.last.growth_points).to eq(0)
      expect(tree.reload.last_seen_at).to be > 1.minute.ago
      expect(Tree.silent(24.hours)).not_to include(tree)
      expect(SilkenNet::Metrics::GP_CONFORMANCE_MISMATCH_TOTAL).not_to have_received(:increment)
      expect(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).not_to have_received(:increment)
    end

    it "rejects a chunk with a tampered ciphertext byte" do
      chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                              dt: 100, status: 0, ttl: 3, fc: 43)
      tampered = chunk.dup
      tampered.setbyte(10, tampered.getbyte(10) ^ 0x01)

      expect { described_class.call(tampered) }.not_to change(TelemetryLog, :count)
      expect(SilkenNet::Metrics::TELEMETRY_CCM_MIC_FAIL_TOTAL).to have_received(:increment).once
    end

    it "rejects a chunk with a tampered MIC" do
      chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                              dt: 100, status: 0, ttl: 3, fc: 44)
      tampered = chunk.dup
      tampered.setbyte(25, tampered.getbyte(25) ^ 0x80) # MIC = chunk bytes 21..28

      expect { described_class.call(tampered) }.not_to change(TelemetryLog, :count)
      expect(SilkenNet::Metrics::TELEMETRY_CCM_MIC_FAIL_TOTAL).to have_received(:increment).once
    end

    # [FW.17 DR] Після відкату БД записи з MIC-фейлом — єдиний вхід `rake keys:probe_epoch`
    # (06_06 §5.8): без байтів у рядку логу інструменту нема з чим працювати.
    it "logs the raw record on a MIC failure — the DR epoch probe reads exactly this" do
      chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                              dt: 100, status: 0, ttl: 3, fc: 44)
      tampered = chunk.dup
      tampered.setbyte(25, tampered.getbyte(25) ^ 0x80)
      allow(Rails.logger).to receive(:warn)

      described_class.call(tampered)

      expect(Rails.logger).to have_received(:warn).with(a_string_including("chunk=#{tampered.unpack1('H*')}"))
    end

    it "rejects a chunk whose cleartext gossip byte was tampered (AAD under MIC)" do
      # [wire-rev2] gossip_ts_lsb (chunk byte 5) їде відкритим; читача на
      # Солдатах немає (SEC.42), а бекенд автентифікує його MIC'ом.
      chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                              dt: 100, status: 0, ttl: 3, fc: 46, gossip_ts_lsb: 0x42)
      tampered = chunk.dup
      tampered.setbyte(5, tampered.getbyte(5) ^ 0xA5)

      expect { described_class.call(tampered) }.not_to change(TelemetryLog, :count)
      expect(SilkenNet::Metrics::TELEMETRY_CCM_MIC_FAIL_TOTAL).to have_received(:increment).once
    end

    # [FW.17] Стан одразу після rotate_tree_via_ratchet!: поточний = K_{v+1},
    # попередній = K_v, яким Солдат шле, доки не закомітить 0x9E.
    context "when the tree is inside a ratchet grace window [FW.17]" do
      let(:next_key_bin) { SecureRandom.random_bytes(16) }

      before do
        hardware_key.update!(previous_aes_key_hex: lora_key_hex,
                             aes_key_hex: next_key_bin.unpack1("H*").upcase)
      end

      it "accepts a frame under the previous key and keeps the grace open" do
        chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                                dt: 100, status: 0, ttl: 3, fc: 300)

        expect { described_class.call(chunk) }.to change(TelemetryLog, :count).by(1)
        expect(hardware_key.reload.previous_aes_key_hex).to eq(lora_key_hex)
        expect(SilkenNet::Metrics::TELEMETRY_CCM_MIC_FAIL_TOTAL).not_to have_received(:increment)
      end

      it "closes the grace on the first MIC pass under the new key, after which the old key is dead" do
        fresh = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                                dt: 100, status: 0, ttl: 3, fc: 301, key: next_key_bin)
        stale = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                                dt: 100, status: 0, ttl: 3, fc: 302)

        expect { described_class.call(fresh) }.to change(TelemetryLog, :count).by(1)
        expect(hardware_key.reload.previous_aes_key_hex).to be_nil
        expect { described_class.call(stale) }.not_to change(TelemetryLog, :count)
        expect(SilkenNet::Metrics::TELEMETRY_CCM_MIC_FAIL_TOTAL).to have_received(:increment).once
      end

      # Ротація застала дерево з кількома кадрами в одному конверті: хоч котрий слот перший, лягають усі.
      it "lands the frames of one batch that were sent on both sides of the switch, in any slot order" do
        frames = [ [ 118, lora_key_bin ], [ 119, lora_key_bin ], [ 120, next_key_bin ] ].map do |fc, key|
          build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25, dt: 100, status: 0, ttl: 3, fc: fc, key: key)
        end

        expect { described_class.call(frames.rotate(2).join) }.to change(TelemetryLog, :count).by(3)
        expect(SilkenNet::Metrics::TELEMETRY_CCM_MIC_FAIL_TOTAL).not_to have_received(:increment)
        expect(hardware_key.reload.previous_aes_key_hex).to be_nil
      end

      it "rejects a frame under neither key and keeps the grace open" do
        chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                                dt: 100, status: 0, ttl: 3, fc: 303, key: SecureRandom.random_bytes(16))

        expect { described_class.call(chunk) }.not_to change(TelemetryLog, :count)
        expect(SilkenNet::Metrics::TELEMETRY_CCM_MIC_FAIL_TOTAL).to have_received(:increment).once
        expect(hardware_key.reload.previous_aes_key_hex).to eq(lora_key_hex)
      end
    end

    # [FW.17] Re-provision (⚖️ 2026-09-28, 03_05 §3.8): нова епоха → новий ключ → свіжий
    # простір нонсів, тож FC нової епохи не є повтором FC старої; а кадр, що пройшов
    # ПОПЕРЕДНІМ ключем під grace, рахується в СТАРІЙ епосі.
    context "when the tree was re-provisioned into a new key epoch [FW.17]" do
      let(:epoch1_key_bin) { SecureRandom.random_bytes(16) }

      def reprovision!
        hardware_key.update!(epoch: 1, key_version: 0, previous_aes_key_hex: lora_key_hex,
                             aes_key_hex: epoch1_key_bin.unpack1("H*").upcase)
      end

      it "accepts the same frame counter again under the new epoch — not a replay" do
        old_frame = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                                    dt: 100, status: 0, ttl: 3, fc: 500)
        expect { described_class.call(old_frame) }.to change(TelemetryLog, :count).by(1)

        reprovision!
        new_frame = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                                    dt: 100, status: 0, ttl: 3, fc: 500, key: epoch1_key_bin)

        expect { described_class.call(new_frame) }.to change(TelemetryLog, :count).by(1)
        expect(SilkenNet::Metrics::TELEMETRY_CCM_FC_REPLAY_REJECTED_TOTAL).not_to have_received(:increment)
      end

      it "keys a straggler under the previous key in the OLD epoch, so the new epoch's same FC still lands" do
        reprovision!
        straggler = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                                    dt: 100, status: 0, ttl: 3, fc: 600)
        fresh     = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                                    dt: 100, status: 0, ttl: 3, fc: 600, key: epoch1_key_bin)

        expect { described_class.call(straggler) }.to change(TelemetryLog, :count).by(1)
        expect(hardware_key.reload.previous_aes_key_hex).to eq(lora_key_hex) # grace ще живий
        # [SEC.40] Кадр grace судить ВЛАСНЕ вікно старої епохи — і його повтор там і ловиться
        # (після першого MIC новим ключем grace закрито, і старий ключ не відкриє вже нічого).
        expect { described_class.call(straggler) }.not_to change(TelemetryLog, :count)
        expect(SilkenNet::Metrics::TELEMETRY_CCM_FC_REPLAY_REJECTED_TOTAL).to have_received(:increment).once
        expect { described_class.call(fresh) }.to change(TelemetryLog, :count).by(1)
      end

      # Нова епоха лічить спочатку, тож за самим номером її перший кадр ставав перед старшими й закривав їм grace.
      { "ahead of" => 2, "behind" => 0 }.each do |place, turn|
        it "lands every frame of a batch that carries the new key's first one #{place} the older ones, and ends on it" do
          reprovision!
          frames = [ [ 600, lora_key_bin ], [ 601, lora_key_bin ], [ 2, epoch1_key_bin ] ].map do |fc, key|
            build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25, dt: 100, status: 0, ttl: 3, fc: fc, key: key)
          end

          expect { described_class.call(frames.rotate(turn).join) }.to change(TelemetryLog, :count).by(3)
          expect(SilkenNet::Metrics::TELEMETRY_CCM_MIC_FAIL_TOTAL).not_to have_received(:increment)
          expect(hardware_key.reload.previous_aes_key_hex).to be_nil
          expect(Tree.find(tree.id).latest_telemetry_log.frame_counter).to eq(2)
        end
      end

      # Рядок старшого кадру забрав збій бази: повторові батча попередній ключ ще потрібен.
      it "keeps the old key for the retry when the database cost the batch an older frame" do
        reprovision!
        frames = [ [ 600, lora_key_bin ], [ 601, lora_key_bin ], [ 2, epoch1_key_bin ] ].map do |fc, key|
          build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25, dt: 100, status: 0, ttl: 3, fc: fc, key: key)
        end
        down = true
        allow(CcmReplayWindow).to receive(:admit!).and_wrap_original do |admit, **frame|
          raise ActiveRecord::ConnectionNotEstablished, "db down" if down && frame[:frame_counter] == 600

          admit.call(**frame)
        end

        expect { described_class.call(frames.join) }.to raise_error(ActiveRecord::ConnectionNotEstablished)
        down = false

        expect { described_class.call(frames.join) }.to change(TelemetryLog, :count).by(1)
        expect(SilkenNet::Metrics::TELEMETRY_CCM_MIC_FAIL_TOTAL).not_to have_received(:increment)
        expect(hardware_key.reload.previous_aes_key_hex).to be_nil
      end
    end

    # [FW.65] Ширина contract-id CCM-ери мусить ДОЇХАТИ від чанка до перевірки mismatch і до
    # алерту відкату — одиничні піни подають її явно й видалення транзієнта не помітили б.
    it "carries the CCM contract-id width to the mismatch check and to the revert alert" do
      latest = create(:bio_contract_firmware, :active, target_hardware_type: "Tree",
                                                        id: BioContractFirmware.maximum(:id).to_i + 200)
      residue = latest.id & TelemetryLog::FW_REPORT_CCM_ID_MASK
      allow(Rails.logger).to receive(:info)
      chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25, dt: 100, status: 0, ttl: 3,
                              fc: 400, fw_report7: 0x80 | residue)

      described_class.call(chunk)

      expect(Rails.logger).not_to have_received(:info).with(/ARCH\.85 OTA Mismatch/)
      # Сервіс алертів у цьому файлі застаблено (рядок 28), тож тут пінимо ДОСТАВКУ ширини;
      # рендер «N (mod 128)» тримає alert_dispatch_service_spec.
      expect(AlertDispatchService).to have_received(:analyze_and_trigger!)
        .with(an_instance_of(TelemetryLog), hash_including(fw_report_id_mask: TelemetryLog::FW_REPORT_CCM_ID_MASK))
    end

    it "rejects a replayed frame counter for the same DID" do
      chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                              dt: 100, status: 0, ttl: 3, fc: 100)

      expect { described_class.call(chunk) }.to change(TelemetryLog, :count).by(1)
      # Same chunk → same FC → біт вікна SEC.40 уже стоїть → reject.
      expect { described_class.call(chunk) }.not_to change(TelemetryLog, :count)
      expect(SilkenNet::Metrics::TELEMETRY_CCM_FC_REPLAY_REJECTED_TOTAL)
        .to have_received(:increment).once
    end

    it "accepts the same frame counter from a different DID (nonce key scoped per-DID)" do
      other_did_hex = "0000BEEF"
      other_extracted = format("SNET-%08X", other_did_hex.to_i(16))
      other_tree = create(:tree, did: other_extracted)
      other_tree.create_device_calibration! if other_tree.device_calibration.nil?
      other_key_hex = SecureRandom.hex(16).upcase
      HardwareKey.create!(
        device_uid: other_extracted,
        aes_key_hex: other_key_hex,
        lorenz_seed_hex: SecureRandom.hex(32).upcase
      )

      c1 = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                           dt: 100, status: 0, ttl: 3, fc: 7)
      c2 = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                           dt: 100, status: 0, ttl: 3, fc: 7,
                           did_hex_arg: other_did_hex,
                           key: [ other_key_hex ].pack("H*"))

      expect { described_class.call(c1) }.to change(TelemetryLog, :count).by(1)
      expect { described_class.call(c2) }.to change(TelemetryLog, :count).by(1)
      expect(SilkenNet::Metrics::TELEMETRY_CCM_FC_REPLAY_REJECTED_TOTAL).not_to have_received(:increment)
    end

    # ⚖️ [SEC.40, founder 2026-10-05] Ковзне вікно на (DID, епоха) замість кешу з TTL 25 год.
    describe "[SEC.40] sliding replay window" do
      # Кадр, що ВАРТИЙ балів (узгоджена заява, m(3600 с) = 19 → 38). ⊕ [DOC-T.131 · W1] Доказом
      # допуску був баланс гаманця; гаманець знято, тож доказ — рядок телеметрії (бали в ньому).
      def frame(fc)
        gp = SilkenNet::Attractor.expected_homeostasis_gp(3600)
        build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25, dt: 100, status: gp, ema: 3600, ttl: 3, fc: fc)
      end

      # Доти анти-повтор жив у `Rails.cache` із TTL 25 год, і справжній кадр, повторений
      # після вікна кешу, проходив MIC і FC-гард та нараховував бали вдруге.
      it "rejects the replay even after the cache is gone — the window lives in FC space, not time" do
        expect { described_class.call(frame(100)) }.to change(TelemetryLog, :count).by(1)
        expect(TelemetryLog.last.growth_points).to be_positive
        Rails.cache.clear

        travel 26.hours do
          expect { described_class.call(frame(100)) }.not_to change(TelemetryLog, :count)
        end
        expect(SilkenNet::Metrics::TELEMETRY_CCM_FC_REPLAY_REJECTED_TOTAL).to have_received(:increment).once
      end

      # Кільце ARCH.35 після аварії спершу везе живі кадри, а бэклог доливає найстаріший.
      it "admits ring backlog below the live top, once" do
        expect { described_class.call(frame(120)) }.to change(TelemetryLog, :count).by(1)
        expect { described_class.call(frame(110)) }.to change(TelemetryLog, :count).by(1)
        expect { described_class.call(frame(110)) }.not_to change(TelemetryLog, :count)
      end

      # Відкат БД: кадри після точки бекапу могли вже лягти в лист якоря, а відновлене вікно
      # їх не памʼятає — DR-фенс (06_06 §5.8) піднімає підлогу.
      it "rejects a frame sent after the backup point once the DB-restore fence is up" do
        described_class.call(frame(200))
        CcmReplayWindow.fence!(frames: 30)

        expect { described_class.call(frame(220)) }.not_to change(TelemetryLog, :count)
        expect { described_class.call(frame(231)) }.to change(TelemetryLog, :count).by(1)
      end

      # Гонка двох воркерів: обидва пройшли пре-фільтр, допуск у транзакції рядка — лише один.
      it "lets a duplicate that slipped past the pre-filter lose the admission inside the row's transaction" do
        expect { described_class.call(frame(300)) }.to change(TelemetryLog, :count).by(1)
        allow(CcmReplayWindow).to receive(:rejection).and_return(nil)

        expect { described_class.call(frame(300)) }.not_to change(TelemetryLog, :count)
        expect(SilkenNet::Metrics::TELEMETRY_CCM_FC_REPLAY_REJECTED_TOTAL).to have_received(:increment).once
      end
    end

    # 🔴 [FW.2 · ARCH.35] Вікно повтору приймає й кадр, старший за вже прийнятий: бэклог кільця Королеви лягає після живих
    # кадрів, а затриманий чужими руками — коли схоче його власник. Рядком він лягає (доказ, лист якоря), а «зараз» каже
    # новіший. Сповіщення й протокол тут справжні: саме вони робили старий кадр сьогоднішнім.
    describe "a frame that a newer one has already overtaken" do
      let(:gateway) { create(:gateway, :online, cluster: tree.cluster) }
      let(:start) { Time.current.change(usec: 0) }
      let(:fires) { tree.ews_alerts.alert_type_fire_detected }

      before do
        allow(AlertDispatchService).to receive(:analyze_and_trigger!).and_call_original
        allow(AlertNotificationWorker).to receive(:perform_async)
        create(:actuator, :fire_siren, gateway: gateway)
        create(:actuator, :water_valve, gateway: gateway)
        Prosopite.pause if defined?(Prosopite) # історія з кількох батчів, а не один запит
      end

      after { Prosopite.resume if defined?(Prosopite) }

      def air(fc, temp: 12, vcap: 3300, dt: 3600, status: 0, **fields)
        build_ccm_chunk(rssi: -70, vcap: vcap, temp: temp, dt: dt, status: status, ttl: 3, fc: fc, **fields)
      end

      # Батч, прийнятий через `after` від початку історії; оброблено тоді ж або пізніше (`processed`).
      def batch(*frames, after:, processed: after)
        travel_to(start + processed) { described_class.call(frames.join, gateway.id, received_at: start + after) }
      end

      def orders = ActuatorCommand.group(:command_payload).count

      it "keeps its row but leaves the last readings, the supply and the presence of the tree to the newer one" do
        batch(air(120, temp: 41, vcap: 3300), after: 0.minutes)

        expect { batch(air(110, temp: 12, vcap: 3100), after: 1.hour) }.to change(TelemetryLog, :count).by(1)

        seen = Tree.find(tree.id)
        expect(seen.latest_telemetry_log.temperature_c).to eq(41)
        expect(seen).to have_attributes(last_seen_at: start, latest_voltage_mv: 3300)
      end

      # Нова епоха ключа лічить спочатку, тож колись доходить і до останнього номера попередньої.
      it "does not become the last one by repeating the top number of the previous key epoch" do
        batch(air(37, temp: 10), after: 0.minutes)
        key = SecureRandom.random_bytes(16)
        hardware_key.update!(epoch: 1, key_version: 0, aes_key_hex: key.unpack1("H*").upcase, previous_aes_key_hex: nil)
        batch(air(61, temp: 41, key: key), after: 1.hour)
        batch(air(37, temp: 5, key: key), after: 2.hours)

        expect(Tree.find(tree.id).latest_telemetry_log.temperature_c).to eq(41)
      end

      # Холодний, виміряний ДО вогню, лягав після гарячого — і читався перервою: другий лист, виконавця знято, протокол удруге.
      it "does not end a fire that is still burning" do
        batch(air(120, temp: 80), after: 0.minutes)
        batch(air(110, temp: 12), after: 10.minutes)
        batch(air(121, temp: 82), after: 20.minutes)

        expect(fires.sole.message_key).to eq("fire_detected")
        expect(AlertNotificationWorker).to have_received(:perform_async).with(fires.sole.id).once
      end

      describe "when it is hot" do
        # Обрив минув, живий кадр уже холодний, а бэклог каже, що посеред обриву горіло: людина мусить про це дізнатись — з
        # часом, якого ми справді певні, — а сирена кликала б на вогонь, якого новіший кадр уже не бачить.
        it "tells a person about the fire, dated no later than the newer frame, and orders no siren for it" do
          batch(air(120, temp: 12), after: 0.minutes)
          batch(air(110, temp: 80), after: 10.minutes)

          expect(fires.sole).to have_attributes(message_key: "fire_reported_late", occurred_at: start)
          expect(AlertNotificationWorker).to have_received(:perform_async).with(fires.sole.id).once
          expect(orders).to be_empty
        end

        it "leaves the siren to the next live hot frame — that fire is a new one" do
          batch(air(120, temp: 12), after: 0.minutes)
          batch(air(110, temp: 80), after: 10.minutes)
          batch(air(121, temp: 82), after: 11.minutes)

          expect(fires.sole).to have_attributes(message_key: "fire_recurred", occurred_at: start + 11.minutes)
          expect(orders).to eq("ACTIVATE_SIREN" => 1, "OPEN_VALVE" => 4)
          expect(AlertNotificationWorker).to have_received(:perform_async).with(fires.sole.id).twice
        end

        # Липневу тривогу взяли й не закрили — вогонь посеред серпневого обриву вона ховати не сміє.
        it "is not swallowed by an old fire alert nobody has closed" do
          batch(air(100, temp: 80), after: 0.minutes)
          batch(air(101, temp: 12), after: 1.hour)
          batch(air(120, temp: 12), after: 30.hours)

          expect { batch(air(110, temp: 81), after: 31.hours) }.not_to change { orders }

          expect(fires.sole).to have_attributes(message_key: "fire_reported_late", occurred_at: start + 30.hours)
          expect(AlertNotificationWorker).to have_received(:perform_async).with(fires.sole.id).twice
        end

        # Про вогонь уже сказав новіший кадр або сусід по бэклогу; закрила людина ту тривогу чи ні — нової події тут немає.
        it "adds nothing to a fire already told about, open or closed" do
          batch(air(120, temp: 80), after: 0.minutes)
          batch(air(110, temp: 79), after: 10.minutes)
          travel_to(start + 12.minutes) { fires.sole.resolve!(user: create(:user, :forester)) }
          batch(air(121, temp: 12), after: 15.minutes)
          batch(air(111, temp: 81), after: 20.minutes)

          expect(fires.sole.message_key).to eq("fire_detected")
          expect(AlertNotificationWorker).to have_received(:perform_async).with(fires.sole.id).once
        end

        # Свіжий живий кадр меж того вогню не рухає: горіло до 120, а той ліг ще до закриття.
        it "makes one letter of the whole fire that the backlog brings frame by frame" do
          batch(air(120, temp: 12), after: 0.minutes)
          batch(air(110, temp: 80), after: 10.minutes)
          travel_to(start + 15.minutes) { fires.sole.resolve!(user: create(:user, :forester)) }
          batch(air(121, temp: 12), after: 20.minutes)
          batch(air(111, temp: 81), air(112, temp: 82), after: 30.minutes)

          expect(fires.sole).to have_attributes(message_key: "fire_reported_late", occurred_at: start)
        end

        # Дві доби без виміру роблять вогонь новим, та лічити їх треба до миті, коли горіло, а не коли бэклог доїхав.
        it "adds nothing to a closed fire even when it lands days later" do
          batch(air(100, temp: 80), after: 0.minutes)
          batch(air(120, temp: 12), after: 3.hours)
          travel_to(start + 4.hours) { fires.sole.resolve!(user: create(:user, :forester)) }
          batch(air(110, temp: 81), after: 3.days)

          expect(fires.count).to eq(1)
        end

        # Два вогні одного обриву: холодний між ними приїхав раніше за найновіший — через іншу Королеву чи частковий бэклог.
        it "is told apart from an earlier late fire by a cold frame that landed before the newest one" do
          batch(air(112, temp: 12), after: 0.minutes)
          batch(air(120, temp: 12), after: 20.minutes)
          batch(air(110, temp: 80), after: 30.minutes)
          batch(air(114, temp: 81), after: 40.minutes)

          expect(fires.sole).to have_attributes(message_key: "fire_reported_late", occurred_at: start + 20.minutes)
          expect(AlertNotificationWorker).to have_received(:perform_async).with(fires.sole.id).twice
        end

        # Два батчі разом: доки цей кадр ішов до запису, про той самий вогонь уже сказав сусід.
        it "orders nothing when another batch has told about the same fire a moment earlier" do
          batch(air(120, temp: 12), after: 0.minutes)
          allow(Rails.cache).to receive(:exist?).and_wrap_original do |original, *key|
            if fires.none?
              create(:ews_alert, :fire, tree: tree, cluster: tree.cluster, message_key: "fire_reported_late",
                                        message_params: { crossed_at: start.utc.iso8601, frame: [ 0, 111 ] })
            end
            original.call(*key)
          end

          batch(air(110, temp: 80), after: 10.minutes)

          expect(fires.sole.message_params["frame"]).to eq([ 0, 111 ])
          expect(orders).to be_empty
        end

        # Лісник погасив і закрив, а звʼязок обірвався: чи горіло знову вже після нього, кадр не каже — тож кажемо ми.
        it "is told about when it may have burned after a person closed the last fire alert" do
          batch(air(100, temp: 80), after: 0.minutes)
          travel_to(start + 1.hour) { fires.sole.resolve!(user: create(:user, :forester)) }
          batch(air(120, temp: 12), after: 9.hours)

          expect { batch(air(110, temp: 80), after: 10.hours) }.to change(fires, :count).by(1)
        end

        # Новіший кадр без температури вогню не гасить: суддя — останній ВИМІРЯНИЙ, тож горить досі, і сирену замовляємо.
        it "still calls for the siren when the newer frame did not measure the temperature" do
          batch(air(120, temp: described_class::CCM_TEMP_UNMEASURED_C), after: 0.minutes)
          batch(air(110, temp: 80), after: 5.minutes)

          expect(fires.sole).to have_attributes(message_key: "fire_detected", occurred_at: start)
          expect(orders).to eq("ACTIVATE_SIREN" => 1, "OPEN_VALVE" => 4)
        end

        it "orders no siren when a newer frame measured cold, even if the newest one measured nothing" do
          batch(air(119, temp: 12), after: 0.minutes)
          batch(air(120, temp: described_class::CCM_TEMP_UNMEASURED_C), after: 1.minute)
          batch(air(110, temp: 80), after: 5.minutes)

          expect(fires.sole.message_key).to eq("fire_reported_late")
          expect(orders).to be_empty
        end

        # Судить ОСТАННІЙ вимір, а не холодний десь посередині: найновіший кадр знову гарячий, тож горить і досі. Доки бэклог
        # не доїхав, той кадр читався старим вогнем — і тиші за собою лишити не сміє.
        it "calls the protocol when the newest measured frame is hot again" do
          batch(air(100, temp: 80), after: 0.minutes)
          batch(air(120, temp: 82), after: 10.minutes)
          batch(air(105, temp: 12), air(112, temp: 12), after: 11.minutes)
          batch(air(110, temp: 81), after: 12.minutes)

          expect(fires.sole).to have_attributes(message_key: "fire_recurred", occurred_at: start + 10.minutes)
          expect(AlertNotificationWorker).to have_received(:perform_async).with(fires.sole.id).twice
        end

        # Конверт після обриву: хвіст вогню, про який давно сказано, холодний кадр — і горить зараз. Хвіст не сміє ні
        # поставити тиші, ні вичерпати межі SEC.10.
        it "is not hidden by the tail of the old fire that came in the same batch" do
          batch(air(100, temp: 80), after: 0.minutes)
          tail = (101..106).map { |fc| air(fc, temp: 79) }

          batch(*tail, air(107, temp: 12), air(120, temp: 82), after: 10.hours)

          expect(fires.sole).to have_attributes(message_key: "fire_recurred", occurred_at: start + 10.hours)
          expect(fires.sole.answered_steps).to contain_exactly("fire_siren", "water_valve")
          expect(AlertNotificationWorker).to have_received(:perform_async).with(fires.sole.id).twice
        end

        # Перший кадр вогню перечекав відмову бази, і сирена спізнилась: добирає її кадр, що горить зараз, а не бэклог.
        it "leaves the late steps of a fire already told about to a live frame of it" do
          batch(air(100, temp: 80), after: 0.minutes, processed: 1.hour)
          batch(air(120, temp: 12), after: 61.minutes)

          expect { batch(air(110, temp: 81), after: 62.minutes) }.not_to change { orders }.from("OPEN_VALVE" => 4)
        end

        it "finishes the late steps itself while that fire still burns" do
          batch(air(100, temp: 80), after: 0.minutes, processed: 1.hour)

          expect { batch(air(101, temp: 81), after: 61.minutes) }.to change { orders["ACTIVATE_SIREN"] }.from(nil).to(1)
          expect(AlertNotificationWorker).to have_received(:perform_async).with(fires.sole.id).once
        end

        # Кадр прийнято ще до того, як людина закрила тривогу, а розібрано після: він живий і гарячий, тож кличемо знову.
        it "calls anew when it is live and the last fire alert is closed, even if closed after its reception" do
          batch(air(100, temp: 80), after: 0.minutes)
          travel_to(start + 10.minutes) { fires.sole.resolve!(user: create(:user, :forester)) }

          expect { batch(air(101, temp: 81), after: 9.minutes, processed: 11.minutes) }.to change(fires, :count).by(1)
        end

        # Новіше за все, що сервер знав до конверта, — живе, хоч сусід по конверту вже холодний і лежить у ранішому слоті.
        it "is live when only its own batch is newer, whatever slot it took" do
          batch(air(42, temp: 12), air(41, temp: 80), after: 0.minutes)

          expect(fires.sole.message_key).to eq("fire_detected")
          expect(orders).to eq("ACTIVATE_SIREN" => 1, "OPEN_VALVE" => 4)
          expect(Tree.find(tree.id).latest_telemetry_log.temperature_c).to eq(12)
        end

        # Перерву між двома вогнями видно лише з холодного кадру, а він лежить у пізнішому слоті того ж батча.
        it "is told apart from the fire of an open alert by a cold record behind it in the batch" do
          batch(air(100, temp: 80), after: 0.minutes)
          batch(air(110, temp: 81), air(105, temp: 12), after: 9.hours)

          expect(fires.sole).to have_attributes(message_key: "fire_recurred", occurred_at: start + 9.hours)
        end

        # Нова епоха ключа починає номери спочатку: тривога торішньої епохи має БІЛЬШИЙ номер, а сказала не про цей вогонь.
        it "is told about even when the last fire alert carries a higher number from the previous key epoch" do
          batch(air(5000, temp: 80), after: 0.minutes)
          key = SecureRandom.random_bytes(16)
          hardware_key.update!(epoch: 1, key_version: 0, aes_key_hex: key.unpack1("H*").upcase, previous_aes_key_hex: nil)
          batch(air(20, temp: 12, key: key), after: 1.hour)

          batch(air(15, temp: 80, key: key), after: 2.hours)

          expect(fires.sole).to have_attributes(message_key: "fire_reported_late", occurred_at: start + 1.hour)
        end

        # Після відмови бази батчі обробляються не за порядком прийому: власний прийом кадру буває раніший за новішого.
        it "is dated by its own reception when that came first" do
          batch(air(120, temp: 12), after: 2.hours)
          batch(air(110, temp: 80), after: 30.minutes, processed: 3.hours)

          expect(fires.sole.occurred_at).to eq(start + 30.minutes)
        end
      end

      # Стан прошивки каже останній кадр: бэклог знає лише те, що було ДО ремонту.
      it "raises no alert about the firmware state the node has already left" do
        batch(air(120), after: 0.minutes)

        expect { batch(air(110, status: 0x60), air(111, fw_report7: 0x80 | 42), after: 10.minutes) }
          .not_to change(EwsAlert, :count)
      end

      # Перехід причини ребуту — за номером кадру: старий кадр зі старою причиною робив наступний живий «новим» збоєм.
      describe "and the reset cause" do
        let(:resets) { tree.ews_alerts.where(message_key: "soldier_reset_fault") }
        let(:iwdg) { ResetCause::CAUSES.index(:iwdg) << 5 }
        let(:power_on) { ResetCause::CAUSES.index(:power_on) << 5 }

        # Вузол озвався за три доби: сусід за номером ліг давніше за швидке вікно, а в ньому — лише старший бэклог.
        it "is not judged against an older frame that arrived later" do
          batch(air(100, diag: power_on), after: 0.minutes)
          batch(air(120, diag: iwdg), after: 1.hour)
          resets.sole.resolve!(user: create(:user, :forester))
          batch(air(110, diag: power_on), after: 2.days)
          batch(air(121, diag: iwdg), after: 3.days)

          expect(resets.count).to eq(1)
        end

        it "still tells about a crash the node had already recovered from, once" do
          batch(air(100, diag: power_on), after: 0.minutes)
          batch(air(120, diag: power_on), after: 1.hour)
          batch(air(110, diag: iwdg), after: 2.hours)
          resets.sole.resolve!(user: create(:user, :forester))
          batch(air(111, diag: iwdg), after: 3.hours)

          expect(resets.count).to eq(1)
        end

        # Перший кадр збою їде бэклогом після того, хто про збій уже сказав, — і після ремонту теж.
        it "adds nothing about a crash that has already been told and repaired" do
          batch(air(100, diag: power_on), after: 0.minutes)
          batch(air(120, diag: iwdg), after: 1.hour)
          resets.sole.resolve!(user: create(:user, :forester))
          batch(air(130, diag: power_on), after: 2.hours)
          batch(air(110, diag: iwdg), after: 3.hours)

          expect(resets.count).to eq(1)
        end
      end

      it "does not count its old contract as the one the node runs now" do
        allow(SilkenNet::Metrics::TELEMETRY_FIRMWARE_MISMATCH_TOTAL).to receive(:increment)
        firmware = create(:bio_contract_firmware, :active, target_hardware_type: "Tree")
        batch(air(120, fw_report7: firmware.id & 0x7F), after: 0.minutes)
        batch(air(110, fw_report7: (firmware.id + 1) & 0x7F), after: 1.hour)

        expect(SilkenNet::Metrics::TELEMETRY_FIRMWARE_MISMATCH_TOTAL).not_to have_received(:increment)
      end

      # Частку покриття й проміжок коми лічать від попереднього прийому: виміряне ДО нього туди не йде, а нові кадри
      # того ж конверта — усі.
      it "stays out of the clocks that run from the previous reception, unlike the new frames of its own batch" do
        coverage = SilkenNet::Metrics::TELEMETRY_DELTA_T_COVERAGE
        coma = SilkenNet::Metrics::TELEMETRY_COMA_TRACE_GAP
        [ coverage, coma ].each { |metric| allow(metric).to receive(:observe) }
        batch(air(120), after: 0.hours)
        batch(air(110), air(111, dt: 0, ema: 3600), air(121), air(122), after: 2.hours)

        expect(coverage).to have_received(:observe).with(1.0).once
        expect(coma).not_to have_received(:observe)

        batch(air(123, dt: 0, ema: 3600), air(124), after: 4.hours)
        expect(coma).to have_received(:observe).with(2.hours).once
      end

      # Пару EMA дає кадр із номером на один меншим — хоч бэклог ліг між ними, хоч їде поруч.
      it "does not part the neighbouring frames of the EMA recurrence" do
        deviation = SilkenNet::Metrics::TELEMETRY_EMA_RECURRENCE_DEVIATION
        allow(deviation).to receive(:observe)
        batch(air(120, dt: 6611, ema: 6506), after: 0.hours)
        batch(air(110, dt: 6500, ema: 3000), after: 1.hour)
        batch(air(121, dt: 7003, ema: 6605), air(112, dt: 6500, ema: 3000), after: 2.hours)

        expect(deviation).to have_received(:observe).with(0, labels: { side: "exact" }).once
      end
    end

    # Частковий збій: два кадри лягли, один — ні. Ретрай кладе рівно його, бо решту відкидає вікно повтору.
    it "raises a database failure after the loop, and the retry lands only the frame it cost" do
      batch = [ 401, 402, 403 ].map { |fc| build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25, dt: 100, status: 0, ttl: 3, fc: fc) }.join
      failing_fc = 402
      allow(CcmReplayWindow).to receive(:admit!).and_wrap_original do |admit, **frame|
        raise ActiveRecord::StatementInvalid, "PG::DiskFull" if frame[:frame_counter] == failing_fc

        admit.call(**frame)
      end

      expect { expect { described_class.call(batch) }.to raise_error(ActiveRecord::StatementInvalid) }
        .to change(TelemetryLog, :count).by(2)
      failing_fc = nil
      expect { described_class.call(batch) }.to change(TelemetryLog, :count).by(1)
    end

    # ── wire-rev2.2 поля (байт 11 · diag · vpd_index) — ledger 03_05 §2.1, FW.66 ─────────

    # Біти diag — дзеркало FW2_DIAG_*; SHA-пін `wire_payload_format` бачить лише рядок
    # формату, а той у rev2.2 не змінився, тож ЗМІСТ байта стереже саме цей пін.
    it "mirrors the wire-rev2.2 diag bits from firmware/common/lora_ccm.h" do
      header = Rails.root.join("firmware/common/lora_ccm.h").read
      fw_bit = ->(name) { header[/#define #{name}\s+(0x\h+)u/, 1]&.to_i(16) }
      expect(fw_bit.call("FW2_DIAG_TIME_UNCERTAIN_BIT")).to eq(described_class::CCM_DIAG_TIME_UNCERTAIN_BIT)
      expect(fw_bit.call("FW2_DIAG_FC_DEGRADED_BIT")).to eq(described_class::CCM_DIAG_FC_DEGRADED_BIT)
      expect(fw_bit.call("FW2_DIAG_RESET_CAUSE_MASK")).to eq(described_class::CCM_DIAG_RESET_CAUSE_MASK)
      expect(header[/#define FW2_DIAG_RESET_CAUSE_SHIFT\s+(\d+)u/, 1]&.to_i)
        .to eq(described_class::CCM_DIAG_RESET_CAUSE_SHIFT)
    end

    # 🔴 Розкладка МІЖ мовами: золотий plaintext, який прошивка мусить дати (`test_ccm.c`
    # G_PT_REV22, там його пінить Pack_CCM_Sensor_Payload), читається звідти ж і йде через
    # справжній розпакувальник. Без цього піна кожна сторона звіряла б розкладку лише сама з
    # собою, а обмін байтів в обох C-функціях разом лишив би обидві сюїти зеленими.
    it "decodes the firmware's golden wire-rev2.2 plaintext (test_ccm.c G_PT_REV22) field by field" do
      src   = Rails.root.join("firmware/test/test_ccm.c").read
      bytes = src[/G_PT_REV22\[[^\]]*\]\s*=\s*\{([^}]*)\}/m, 1].to_s.scan(/0x(\h{2})/).flatten
      expect(bytes.size).to eq(14)
      allow(SilkenNet::Metrics::FW2_FC_DEGRADED_REPORTS_TOTAL).to receive(:increment)
      chunk = build_ccm_chunk_from_plaintext(did_hex: did_hex, key: lora_key_bin, rssi: -70, fc: 60,
                                             plaintext: bytes.map { |h| h.to_i(16) }.pack("C*"))

      expect { described_class.call(chunk) }.to change(TelemetryLog, :count).by(1)
      expect(TelemetryLog.last).to have_attributes(
        voltage_mv: 3300,                    # PT[0..1]
        temperature_c: -7.0,                 # PT[2]
        firmware_report_reverted?: true,     # PT[3] = 0xAA
        firmware_report_contract_id: 42,
        metabolism_s: 0xFFFF,                # PT[4..5]
        mesh_ttl: 3,                         # PT[7]
        time_unsynced_fallback: true,        # PT[10] біт 4
        reset_cause: "hardfault",            # PT[10] біти 7..5 = 6
        acoustic_events: nil,
        vpd: nil                             # PT[11] — колонка чекає шкали HW.32
      )
      expect(SilkenNet::Metrics::FW2_FC_DEGRADED_REPORTS_TOTAL).to have_received(:increment) # PT[10] біт 0
    end

    # fc_degraded — метрика; reset_cause — колонка (FW.59), voc_attempt споживача не має, і саме
    # тому старий декодер (thr_invalid/fauna) мовчить: код ребуту не сміє читатись «порогами TinyML».
    it "surfaces fc_degraded as a metric and reads no TinyML/fauna bits from the new diag fields" do
      allow(SilkenNet::Metrics::FW2_FC_DEGRADED_REPORTS_TOTAL).to receive(:increment)
      allow(Rails.logger).to receive(:warn).and_call_original

      diag  = (6 << 5) | 0x08 | 0x01 # reset_cause=HardFault | voc_attempt | fc_degraded
      chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                              dt: 100, status: 0, ttl: 3, fc: 49, diag: diag)

      expect { described_class.call(chunk) }.to change(TelemetryLog, :count).by(1)
      expect(SilkenNet::Metrics::FW2_FC_DEGRADED_REPORTS_TOTAL).to have_received(:increment)
      expect(Rails.logger).not_to have_received(:warn).with(/FW\.18b|FW\.42/)
      expect(TelemetryLog.last).to have_attributes(time_unsynced_fallback: false, reset_cause: "hardfault")
    end

    # ⚖️ [FW.59] Причина ребуту — колонка кожного CCM-рядка (стан, не подія); перехід судить
    # AlertDispatchService (тут заглушений — його пінить alert_dispatch_service_spec на рядках БД).
    it "records the reset cause of every CCM frame, the ECB-free 'not reported' code included" do
      chunk = ->(fc, diag) { build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25, dt: 100, status: 0, ttl: 3, fc: fc, diag: diag) }

      described_class.call(chunk.call(53, 4 << 5)) # iwdg
      described_class.call(chunk.call(54, 0))      # прошивка без джерела причини
      expect(TelemetryLog.order(:created_at).last(2).map(&:reset_cause)).to eq(%w[iwdg unknown])
    end

    # [ARCH.41-B] «Час невідомий» CCM-кадр несе бітом diag, а не кодом 0xFE в акустиці.
    it "flags time_unsynced_fallback from the diag time_uncertain bit" do
      chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                              dt: 100, status: 0, ttl: 3, fc: 52, diag: 0x10)

      expect { described_class.call(chunk) }.to change(TelemetryLog, :count).by(1)
      log = TelemetryLog.last
      expect(log.time_unsynced_fallback).to be(true)
      expect(log.acoustic_events).to be_nil
    end

    it "keeps the vpd column nil until HW.32 calibration defines the index scale" do
      chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                              dt: 100, status: 0, ttl: 3, fc: 50, vpd_index: 77)

      expect { described_class.call(chunk) }.to change(TelemetryLog, :count).by(1)
      expect(TelemetryLog.last.vpd).to be_nil
    end

    # 🔴 Байт 19 у rev2.2 — лише VPD: його старший біт більше НЕ відкат (доти звіт їхав тут).
    it "never reads a revert from the vpd byte" do
      chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                              dt: 100, status: 0, ttl: 3, fc: 51, vpd_index: 0x80 | 42)

      expect { described_class.call(chunk) }.to change(TelemetryLog, :count).by(1)
      expect(TelemetryLog.last.firmware_report_reverted?).to be(false)
    end

    # [SEC.20 · wire-rev2.2] Байт 11 несе contract-звіт [rev:1|id7] —
    # unpacker складає його у 16-бітну fw_report-семантику.
    it "assembles the SEC.20 fw-report from byte 11 (running contract)" do
      chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                              dt: 100, status: 0, ttl: 3, fc: 53, fw_report7: 42)

      expect { described_class.call(chunk) }.to change(TelemetryLog, :count).by(1)
      log = TelemetryLog.last
      expect(log.firmware_report_semantic?).to be(true)
      expect(log.firmware_report_reverted?).to be(false)
      expect(log.firmware_report_contract_id).to eq(42)
    end

    it "raises the reverted flag from the byte-11 high bit (SEC.20 baseline-revert)" do
      chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                              dt: 100, status: 0, ttl: 3, fc: 54,
                              fw_report7: 0x80 | 42)

      expect { described_class.call(chunk) }.to change(TelemetryLog, :count).by(1)
      log = TelemetryLog.last
      expect(log.firmware_report_reverted?).to be(true)
      expect(log.firmware_report_contract_id).to eq(42)
    end

    # 🔴 0xFE у байті 11 — звичайний звіт (відкат id 126), НЕ ECB-сентинел часу: цей байт
    # ARCH.41-B-нейтралізації не проходить, інакше відкат губився б, а час «невідомим» ставав.
    it "reads 0xFE in byte 11 as a revert of contract 126, never as the ECB time sentinel" do
      chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                              dt: 100, status: 0, ttl: 3, fc: 55, fw_report7: 0xFE)

      expect { described_class.call(chunk) }.to change(TelemetryLog, :count).by(1)
      log = TelemetryLog.last
      expect(log.firmware_report_reverted?).to be(true)
      expect(log.firmware_report_contract_id).to eq(126)
      expect(log.time_unsynced_fallback).to be(false)
    end

    # 🔴 [скіл firmware #25] Panic-кадр rev2.2 несе в байті 11 той самий звіт, не код 0xFF —
    # робочий контракт у зойку відкатом не читається (інакше critical-алерт на кожну паніку).
    it "reads a panic frame's byte 11 as the running report, not as a revert" do
      chunk = build_ccm_chunk(rssi: -70, vcap: 0, temp: 0,
                              dt: 0, status: 0x80, ttl: 5, fc: 56, fw_report7: 5, ema: 0)

      expect { described_class.call(chunk) }.to change(TelemetryLog, :count).by(1)
      log = TelemetryLog.last
      expect(log.panic).to be(true)
      expect(log.firmware_report_reverted?).to be(false)
      expect(log.firmware_report_contract_id).to eq(5)
    end

    it "drops the Queen-sentinel CCM packet (DID=0) without raising or committing a log" do
      # CCM path does not support Queen self-telemetry — see process_ccm_chunk.
      chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                              dt: 100, status: 0, ttl: 3, fc: 1,
                              did_hex_arg: "00000000",
                              key: ("\x00".b * 16))

      expect { described_class.call(chunk) }.not_to change(TelemetryLog, :count)
      expect(SilkenNet::Metrics::TELEMETRY_CCM_MIC_FAIL_TOTAL).not_to have_received(:increment)
    end

    it "skips a chunk shorter than the CCM stride" do
      chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                              dt: 100, status: 0, ttl: 3, fc: 1)
      expect { described_class.call(chunk[0..23]) }.not_to change(TelemetryLog, :count)
    end

    it "rejects sensor data outside the safe voltage range (post-decrypt sanity check)" do
      chunk = build_ccm_chunk(rssi: -70, vcap: 5500, temp: 25,
                              dt: 100, status: 0, ttl: 3, fc: 50)
      expect { described_class.call(chunk) }.not_to change(TelemetryLog, :count)
    end

    it "stores the server recompute × 2 when the device claim conforms" do
      # [FW.66 (Б)] Бали CCM-кадру рахує сервер: m(ema = 3600 с) → 19, рядок — 38.
      gp = SilkenNet::Attractor.expected_homeostasis_gp(3600)
      chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                              dt: 100, status: gp, ttl: 3, fc: 200, ema: 3600)
      expect { described_class.call(chunk) }.to change(TelemetryLog, :count).by(1)
      expect(TelemetryLog.last.growth_points).to eq(gp * 2)
    end

    it "falls back to the 21B ECB path when the feature flag is unset" do
      ENV.delete("TELEMETRY_CCM_ENABLED")
      ecb_chunk = build_chunk(did_hex, -70, 3500, 25, 5, 100, 0, 3)
      expect { described_class.call(ecb_chunk) }.to change(TelemetryLog, :count).by(1)
      expect(SilkenNet::Metrics::TELEMETRY_CCM_DECRYPT_OK_TOTAL).not_to have_received(:increment)
    end

    # ------------------------------------------------------------------
    # Coverage gaps for the CCM uplink guards.
    # Every branch below corresponds to a real-logic guard (unknown
    # device, missing/invalid key, gateway routing, fw nibble,
    # broad rescue) — NOT defensive `&.`-nil padding.
    # ------------------------------------------------------------------

    it "drops the chunk and flags fraud when the DID is not in the trees cache" do
      allow(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).to receive(:increment)
      allow(Rails.logger).to receive(:warn)

      unknown_did_hex = "DEADC0DE"
      chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                              dt: 100, status: 0, ttl: 3, fc: 11,
                              did_hex_arg: unknown_did_hex)

      expect { described_class.call(chunk) }.not_to change(TelemetryLog, :count)
      expect(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).to have_received(:increment).once
      expect(SilkenNet::Metrics::TELEMETRY_CCM_DECRYPT_OK_TOTAL).not_to have_received(:increment)
      expect(Rails.logger).to have_received(:warn)
        .with(a_string_matching(/\[CCM Uplink\] DID SNET-DEADC0DE не знайдено/))
    end

    it "drops the chunk when the tree has no HardwareKey row at all" do
      # Covers the `&.` else branch on `tree.hardware_key&.binary_key`
      # — the cache LEFT-JOINs HardwareKey, so a tree may exist without
      # a provisioned key (de-provisioned device / registration glitch).
      allow(Rails.logger).to receive(:warn)
      # Encrypt with a throwaway key so the chunk is well-formed; service
      # rejects it before attempting decrypt anyway.
      throwaway_key = "\x00".b * 16
      chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                              dt: 100, status: 0, ttl: 3, fc: 12, key: throwaway_key)
      hardware_key.destroy!

      expect { described_class.call(chunk) }.not_to change(TelemetryLog, :count)
      expect(SilkenNet::Metrics::TELEMETRY_CCM_MIC_FAIL_TOTAL).to have_received(:increment).once
      expect(Rails.logger).to have_received(:warn)
        .with(a_string_matching(/\[CCM\] DID .+ missing\/invalid LoRa AES-128 key.*got nil/))
    end

    it "drops the chunk when the LoRa AES key has the wrong byte size" do
      allow(Rails.logger).to receive(:warn)
      # 24-byte blob fails the AES-128 size guard without changing the
      # DB-level validation on aes_key_hex (which would reject the raw
      # update). Stubbing keeps the path strictly about the in-memory
      # size check the service performs after key load.
      allow_any_instance_of(HardwareKey).to receive(:binary_key).and_return("A" * 24)

      chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                              dt: 100, status: 0, ttl: 3, fc: 13)

      expect { described_class.call(chunk) }.not_to change(TelemetryLog, :count)
      expect(SilkenNet::Metrics::TELEMETRY_CCM_MIC_FAIL_TOTAL).to have_received(:increment).once
      expect(Rails.logger).to have_received(:warn)
        .with(a_string_matching(/missing\/invalid LoRa AES-128 key \(expected 16 bytes, got 24\)/))
    end

    # ⚖️ [FW.66 (Б) · S8] Лист v2: рядок несе сирий кадр ефіру — чанк без RSSI, який дописала
    # Королева (MIC його не покриває), з байтом gossip (він в AAD) — і проходить CHECK бази.
    it "persists the 30-byte air frame as a v2 leaf — the chunk without the Queen's RSSI byte" do
      chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25, dt: 100, status: 0, ttl: 3, fc: 61)

      expect { described_class.call(chunk) }.to change(TelemetryLog, :count).by(1)
      log = TelemetryLog.last
      expect(log.leaf_version).to eq(2)
      expect(log.raw_record).to eq(chunk.byteslice(0, 4) + chunk.byteslice(5, 26))
      expect(log.raw_record.bytesize).to eq(30)
    end

    it "records gateway uid when the CCM packet is routed via a known gateway" do
      gateway = create(:gateway)
      chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                              dt: 100, status: 0, ttl: 3, fc: 14)

      expect { described_class.call(chunk, gateway.id) }.to change(TelemetryLog, :count).by(1)
      expect(TelemetryLog.last.queen_uid).to eq(gateway.uid)
    end

    # ⚖️ [FW.66 (Б) · «утримання» GP, founder 2026-10-10 — `03_04 §7.3` присуд (1)] Бали CCM-кадру
    # рахує СЕРВЕР (`expected_homeostasis_gp` над EMA-входом кадру), а байт статусу пристрою —
    # тест відповідності: розбіжність = нуль балів кадру й власний лічильник, fraud не чіпається.
    describe "GP hold — the server recompute decides the points, the claim is a conformance test" do
      let(:ema) { 3600 }
      let(:gp) { SilkenNet::Attractor.expected_homeostasis_gp(ema) }

      before do
        allow(Rails.logger).to receive(:warn)
        allow(SilkenNet::Metrics::GP_CONFORMANCE_MISMATCH_TOTAL).to receive(:increment)
        allow(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).to receive(:increment)
      end

      def ccm_row(status:, fc:, ema: self.ema, dt: 200)
        chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25, dt: dt, status: status, ttl: 3, fc: fc, ema: ema)
        expect { described_class.call(chunk) }.to change(TelemetryLog, :count).by(1)
        TelemetryLog.last
      end

      it "credits 2 × recompute and stays silent when the claim matches byte-exactly" do
        expect(ccm_row(status: gp, fc: 41).growth_points).to eq(gp * 2)
        expect(SilkenNet::Metrics::GP_CONFORMANCE_MISMATCH_TOTAL).not_to have_received(:increment)
        expect(Rails.logger).not_to have_received(:warn).with(a_string_matching(/GP Conformance/))
      end

      it "withholds the frame's points on a diverging claim — own counter, never the fraud page" do
        bad_gp = gp == SilkenNet::Attractor::GP_HOMEO_MAX ? gp - 1 : gp + 1

        # Рядок пишеться (вимір лишається), бали — ні: ні відкладено, ні шляхом повернення.
        expect(ccm_row(status: bad_gp, fc: 42).growth_points).to eq(0)
        expect(SilkenNet::Metrics::GP_CONFORMANCE_MISMATCH_TOTAL).to have_received(:increment).once
        expect(SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL).not_to have_received(:increment)
        expect(Rails.logger).to have_received(:warn)
          .with(a_string_matching(/GP Conformance.*gp=#{bad_gp} ≠ перерахунок\(ema=3600s\)=#{gp}/))
      end

      # 03_05 §2.1 (⚖️ делеговано 2026-10-10): коди 1 і 2 CCM-ери — резерв. Код 1 доти проходив
      # як ECB-ний `stress` і отримував бали; тепер — порушення. Бали в обох рядках УЗГОДЖЕНІ з
      # перерахунком, тож червоніє саме гілка коду, а не розбіжність балів.
      it "withholds the points of the reserved status codes 1 and 2 even with a matching gp" do
        stress_row  = ccm_row(status: (1 << 5) | gp, fc: 43)
        anomaly_row = ccm_row(status: (2 << 5) | gp, fc: 44)

        expect([ stress_row.growth_points, anomaly_row.growth_points ]).to eq([ 0, 0 ])
        expect(SilkenNet::Metrics::GP_CONFORMANCE_MISMATCH_TOTAL).to have_received(:increment).twice
        expect(Rails.logger).to have_received(:warn).with(a_string_matching(/резервний код статусу 1/))
      end

      it "trusts vm_error and skips panic frames without judging them" do
        vm_row    = ccm_row(status: (3 << 5) | gp, fc: 45)
        panic_row = ccm_row(status: 0x80 | gp, fc: 46) # 0x80 = PanicFlag

        expect([ vm_row.growth_points, panic_row.growth_points ]).to eq([ 0, 0 ])
        expect(SilkenNet::Metrics::GP_CONFORMANCE_MISMATCH_TOTAL).not_to have_received(:increment)
      end

      it "reads the unmeasured EMA as zero points, and an honest zero claim as conformant" do
        unknown = SilkenNet::Attractor::DELTA_T_UNKNOWN_S

        expect(ccm_row(status: 0, fc: 47, ema: unknown, dt: 0).growth_points).to eq(0)
        expect(SilkenNet::Metrics::GP_CONFORMANCE_MISMATCH_TOTAL).not_to have_received(:increment)
      end

      # «Не виміряно» виключене з БАЛІВ, не з ТЕСТУ: справжній контракт на EMA = 0 заявляє нуль,
      # тож ненульова заява — той самий слід чужого контракту, і лічильник його бачить.
      it "still judges a non-zero claim at the unmeasured EMA — a foreign contract's trace" do
        unknown = SilkenNet::Attractor::DELTA_T_UNKNOWN_S

        expect(ccm_row(status: gp, fc: 48, ema: unknown, dt: 0).growth_points).to eq(0)
        expect(SilkenNet::Metrics::GP_CONFORMANCE_MISMATCH_TOTAL).to have_received(:increment).once
      end
    end

    # [SEC.20] mesh_ctrl fw-нібл = C-image epoch (транзієнт): contract-звіт
    # їде байтом 11 (wire-rev2.2), тож нібл БІЛЬШЕ НЕ пише у firmware_version_id.
    it "keeps the mesh fw-nibble out of firmware_version_id (byte-11 report owns the column)" do
      chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                              dt: 100, status: 0, ttl: 3, fw_nibble: 7, fc: 15)

      expect { described_class.call(chunk) }.to change(TelemetryLog, :count).by(1)
      log = TelemetryLog.last
      expect(log.firmware_version_id).to eq(TelemetryLog::FW_REPORT_SEMANTIC_BIT)
      expect(log.firmware_report_contract_id).to eq(0)
    end

    it "logs and swallows a StandardError raised inside commit_telemetry on the CCM path" do
      allow(Rails.logger).to receive(:error)
      allow_any_instance_of(described_class).to receive(:commit_telemetry)
        .and_raise(StandardError, "boom in commit")

      chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                              dt: 100, status: 0, ttl: 3, fc: 18)

      expect { described_class.call(chunk) }.not_to raise_error
      expect(Rails.logger).to have_received(:error)
        .with(a_string_matching(/\[CCM Telemetry Error\] DID .+: boom in commit/))
    end

    # ⚖️ [FW.66 (Б)] CCM-ера Лоренца не має, тож `K_seed` цей шлях не читає: дерево без
    # зерна дістає рядок, а не `MissingLorenzSeedError` (доти тут пінили re-raise).
    it "lands a CCM row for a tree without a K_seed — the CCM path never reads it" do
      allow_any_instance_of(HardwareKey).to receive(:binary_lorenz_seed).and_return(nil)

      chunk = build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25,
                              dt: 100, status: 0, ttl: 3, fc: 19)

      expect { described_class.call(chunk) }.to change(TelemetryLog, :count).by(1)
      expect(TelemetryLog.last.attributes.values_at("z_value", "lorenz_state_x", "lorenz_state_y", "lorenz_state_z"))
        .to all(be_nil)
      expect(SilkenNet::Attractor).not_to have_received(:calculate_z_from_state)
    end

    # [SEC.42 (б), друга вісь] Узгодженість EMA з потоком сирих — спостереження на справжньому шляху
    # конверта: попередній кадр дає БД (у вікні) або сусід у тому ж конверті, а судить лише суміжний FC.
    describe "[SEC.42 (б), друга вісь] узгодженість EMA з потоком сирих" do
      let(:metric) { SilkenNet::Metrics::TELEMETRY_EMA_RECURRENCE_DEVIATION }

      before do
        allow(metric).to receive(:observe)
        allow(SilkenNet::Metrics::GP_CONFORMANCE_MISMATCH_TOTAL).to receive(:increment)
      end

      # Заява балів узгоджена з EMA кадру — щоб приклади не лічили чужої розбіжності.
      def ema_frame(fc:, dt:, ema:)
        build_ccm_chunk(rssi: -70, vcap: 3500, temp: 25, dt: dt, ema: ema, ttl: 3, fc: fc,
                        status: SilkenNet::Attractor.expected_homeostasis_gp(ema))
      end

      it "чесна пара з попереднім кадром у БД — 0 (golden-рядки прошивки 3 → 4)" do
        described_class.call(ema_frame(fc: 30, dt: 6611, ema: 6506))
        described_class.call(ema_frame(fc: 31, dt: 7003, ema: 6605))

        expect(metric).to have_received(:observe).with(0, labels: { side: "exact" }).once
      end

      it "фальсифікатор, що тримає EMA нижче сирого, читається боком short, а лог називає вузол" do
        allow(Rails.logger).to receive(:info).and_call_original
        described_class.call(ema_frame(fc: 30, dt: 6500, ema: 3000))
        described_class.call(ema_frame(fc: 31, dt: 6500, ema: 3000))

        expect(metric).to have_received(:observe).with(700, labels: { side: "short" }).once
        expect(Rails.logger).to have_received(:info).with(a_string_including("[SEC.42 (б)]", tree.did, "fc=31"))
      end

      it "пару дає й сусід у тому ж конверті — за FC, а не за порядком кадрів" do
        described_class.call(ema_frame(fc: 41, dt: 7003, ema: 6605) + ema_frame(fc: 40, dt: 6611, ema: 6506))

        expect(metric).to have_received(:observe).with(0, labels: { side: "exact" }).once
      end

      # Спостереження не сміє валити конверт: збій читання попередніх кадрів лишає пари без суду, а рядок і
      # допуск кадру — на своєму шляху.
      it "збій читання попередніх кадрів не зупиняє конверт" do
        described_class.call(ema_frame(fc: 30, dt: 6611, ema: 6506))
        allow(Rails.logger).to receive(:warn).and_call_original
        allow_any_instance_of(described_class).to receive(:previous_ccm_rows)
          .and_raise(ActiveRecord::StatementInvalid, "canceling statement due to statement timeout")

        expect { described_class.call(ema_frame(fc: 31, dt: 7003, ema: 6605)) }.to change(TelemetryLog, :count).by(1)
        expect(metric).not_to have_received(:observe)
        expect(Rails.logger).to have_received(:warn).with(a_string_including("[SEC.42 (б)]"))
      end

      it "розрив FC (втрата чи паніка між кадрами) пари не дає" do
        described_class.call(ema_frame(fc: 30, dt: 6611, ema: 6506))
        described_class.call(ema_frame(fc: 32, dt: 7003, ema: 6605))

        expect(metric).not_to have_received(:observe)
      end

      it "попередній кадр за вікном не шукається" do
        travel_to(Telemetry::EmaRecurrence::PREVIOUS_FRAME_WINDOW.ago - 1.hour) do
          described_class.call(ema_frame(fc: 30, dt: 6611, ema: 6506))
        end
        described_class.call(ema_frame(fc: 31, dt: 7003, ema: 6605))

        expect(metric).not_to have_received(:observe)
      end
    end
  end

  # [FW.50 · ARCH.102] 0 мВ VDDA — слід відмови АЦП, не вимір: живий MCU нижче ~1.8 В кадру
  # не шле, тож рядок пише NULL («не виміряно»), а не браунаут.
  describe "ADC-failure zero on the supply field" do
    it "writes the ECB row with voltage NULL, not 0 mV" do
      described_class.call(build_chunk(did_hex, -70, 0, 25, 5, 100, 10, 3))
      expect(TelemetryLog.last.voltage_mv).to be_nil
    end
  end

  # ⊕ [DOC-T.131 · W1] Гарди зарахування (нуль балів, порода без коефіцієнта) знято разом із гаманцем.

  # 🔴 СПОВІЩЕННЯ ⊥ РЯДОК. Коли кличеться dispatch, рядок уже закомічено, тож його збій не
  # робить чанк провальним. (⊕ [DOC-T.131 · W1] Друга половина гарда — кредит гаманця ПІСЛЯ dispatch —
  # знята разом із гаманцем.) `commit_telemetry` спільний для ECB і CCM.
  describe "notification ⊥ row around the alert dispatch" do
    let(:gp_frame) { build_chunk(did_hex, -70, 3500, 25, 0, 100, 10, 3) } # wire gp=10 → 20

    it "keeps the committed row when the dispatch raises; the failure is logged and reported" do
      allow(AlertDispatchService).to receive(:analyze_and_trigger!).and_raise(StandardError, "dispatch down")
      allow(Rails.logger).to receive(:error).and_call_original
      allow(SilkenNet::SentryReport).to receive(:capture)

      expect { described_class.call(gp_frame) }.to change(TelemetryLog, :count).by(1)

      expect(Rails.logger).to have_received(:error).with(/#{extracted_did}.*StandardError: dispatch down/)
      expect(SilkenNet::SentryReport).to have_received(:capture)
        .with(an_instance_of(StandardError), extra: { did: extracted_did })
    end
  end
end
