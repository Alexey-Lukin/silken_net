# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [L1 QATT] Trust-origin L1 — Queen-attestation батч-конверта.
# Канон: 05_02 «Trust-origin ladder» + 03_05 §2.2 (wire);
# firmware-дзеркало: firmware/common/queen_attest.h + test_queen_attest.c.
#
# Golden-KAT нижче — ТІ САМІ входи, що в firmware/test/test_queen_attest.c:
# C-сторона деривує підпис через Monocypher і звіряє з OpenSSL; ця спека —
# третя незалежна реалізація (ruby `ed25519` gem). Усі три мусять збігатися
# байт-у-байт (Ed25519 детермінований, RFC 8032).
RSpec.describe UnpackTelemetryWorker, type: :worker do
  let(:cluster) { create(:cluster) }
  let(:gateway) { create(:gateway, cluster: cluster, ip_address: "10.0.0.1") }
  let(:key_record) { create(:hardware_key, device_uid: gateway.uid) }

  # Жива пара для повних worker-сценаріїв (golden-пара — окремо нижче)
  let(:keypair) { Ed25519Crypto::SigningService.generate_keypair }

  # Розпакувальник повертає зведення; «закомічено хоч один рядок» вирішує, чи конверт розпаковано [S8b].
  let(:committed_summary) { TelemetryUnpackerService::Summary.new(records: 1, committed: 1, statuses: {}, panics: 0) }

  before do
    key_record.update!(ed25519_public_key_hex: keypair[:public_key_hex])
    allow(TelemetryUnpackerService).to receive(:call).and_return(committed_summary)
    allow(Turbo::StreamsChannel).to receive(:broadcast_prepend_to)
    allow(Turbo::StreamsChannel).to receive(:broadcast_remove_to)
    allow(ActionCable.server).to receive(:broadcast)
  end

  # [TEST.16] Шифрування як у Queen — ОДИН дім, `TelemetryChunkHelper`.
  # Локальна копія тут пропускала `cipher.padding = 0`, тож PKCS#7 дописував
  # зайвий блок `16 × \x10`, який прод-декрипт віддавав як частину plaintext;
  # невидимо, бо споживач у цьому файлі заглушений, а residue той самий.
  def encrypt_body(data, key) = encrypt_queen_batch(data, key: key)

  # Підписаний конверт v2 РІВНО як Queen_Send_Batch ([ARCH.54]):
  # [ver:1][ts:4 BE][seq:4 BE][health:8][IV][ct][sig:64];
  # message = TAG ‖ uid_len ‖ uid ‖ <усе без хвостового sig>.
  # Health-дефолти = golden-входи C-дзеркала (test_queen_attest.c); `ts` — поточний, бо старий живості не доводить
  # [ARCH.109], і golden-час KAT передає сам.
  def golden_health
    { uptime_min: 5310, cifo_fill: 42, lora_rx_drops: 3,
      coap_fail: 1, csq: 17, flags: 0 }
  end

  # Королева CCM-ери ставить біт ери в заголовку кожного конверта (`queen/main.c`, `QATT_HFLAG_CCM_ERA`).
  def ccm_health = golden_health.merge(flags: GatewayTelemetryLog::HFLAG_CCM_ERA)

  def pack_health(h)
    up = h[:uptime_min]
    [ (up >> 16) & 0xFF, (up >> 8) & 0xFF, up & 0xFF,
      h[:cifo_fill], h[:lora_rx_drops], h[:coap_fail], h[:csq], h[:flags] ].pack("C8")
  end

  def build_signed_payload(seed_hex:, uid:, iv_ct:, ts: Time.current.to_i, seq: 7,
                           version: 0x02, health: golden_health)
    header = [ version, ts, seq ].pack("CNN") + pack_health(health || golden_health)
    body = header + iv_ct
    message = described_class::QATT_DOMAIN_TAG + [ uid.bytesize ].pack("C") + uid.b + body
    sig_hex = Ed25519Crypto::SigningService.sign(seed_hex, message)
    body + [ sig_hex ].pack("H*")
  end

  def alert_rule(uid)
    YAML.safe_load(Rails.root.join("deploy/grafana/alerts/silkennet-alerts.yaml").read, aliases: true)
        .fetch("groups").flat_map { |group| group.fetch("rules") }.find { |rule| rule["uid"] == uid }
  end

  # Очима правила: селектор — з yaml, приріст — зі справжнього реєстру.
  def seen_by(uid)
    expr = alert_rule(uid).fetch("data").filter_map { |datum| datum.dig("model", "expr") }.join
    expr.scan(/(silkennet_\w+)(?:\{([^}]*)\})?/).sum do |name, matchers|
      wanted = matchers.to_s.scan(/(\w+)="([^"]*)"/).to_h.transform_keys(&:to_sym)
      SilkenNet::Metrics::REGISTRY.get(name.to_sym).values.sum { |labels, value| wanted <= labels ? value : 0 }
    end
  end

  # Скількох відмов у вікні досить, щоб правило запалило: `rate` ділить приріст на вікно, `increase` — ні, а поріг судить
  # те, що вийшло. Правило, чий лічильник росте, а порогу не дістає, не будить нікого.
  def rejects_to_fire(uid)
    models = alert_rule(uid).fetch("data").map { |datum| datum.fetch("model") }
    window_s = models.filter_map { |model| model["expr"] }.sole[/\Arate\(.*\[(\d+)m\]\)\z/, 1].to_i * 60

    case models.filter_map { |model| model.dig("conditions", 0, "evaluator") }.sole.values_at("type", "params")
    in [ "gt", [ threshold ] ] then (threshold * [ window_s, 1 ].max).floor + 1
    end
  end

  def fire(uid) = change { seen_by(uid) }.by_at_least(rejects_to_fire(uid))
  def spare(uid) = change { seen_by(uid) }.by(0)

  describe "golden-KAT parity (дзеркало firmware/test/test_queen_attest.c)" do
    # "SILKEN-NET-L1-QATT-GOLDEN-SEED!!" — ASCII-байти C-масиву GOLDEN_SEED
    let(:golden_seed_hex) { "SILKEN-NET-L1-QATT-GOLDEN-SEED!!".unpack1("H*") }
    let(:golden_uid)      { "SNET-Q-A1B2C3D4" }
    let(:golden_iv)       { [ "00112233445566778899aabbccddeeff" ].pack("H*") }
    let(:golden_ct) do
      [ "deadbeef0102030405060708090a0b0cc0ffee00102030405060708090a0b0c0" ].pack("H*")
    end
    let(:golden_pub_hex) { "963058b4a0e2686c7dfcd823bd59643f941aebffbba13336ed2d41d2fd22d2b0" }
    let(:golden_sig_hex) do
      "c7b5e07db501233eed0a43d10a1988f4ba0b0a3a59ac2d39cf0c542b7be2d266" \
        "82bf0a1d31533b3405ae2f691648308e7ddbfd0e507934ce235161f572c2b40f"
    end

    it "derives the same public key as Monocypher/OpenSSL" do
      expect(Ed25519Crypto::SigningService.public_key_from_seed(golden_seed_hex))
        .to eq(golden_pub_hex)
    end

    it "produces the byte-identical envelope signature" do
      payload = build_signed_payload(
        seed_hex: golden_seed_hex, uid: golden_uid, iv_ct: golden_iv + golden_ct, ts: 1_750_000_000
      )
      expect(payload.byteslice(-64, 64).unpack1("H*")).to eq(golden_sig_hex)
      # residue-дискримінатор: підписаний ≡ 1 (mod 16), legacy ≡ 0
      expect(payload.bytesize % 16).to eq(described_class::QATT_RESIDUE)
    end
  end

  describe "#perform з підписаним конвертом" do
    let(:raw_data) { "ATTESTED_BATCH_DATA_123" }
    let(:iv_ct)    { encrypt_body(raw_data, key_record.binary_key) }
    let(:payload)  { build_signed_payload(seed_hex: keypair[:seed_hex], uid: gateway.uid, iv_ct: iv_ct) }
    let(:encoded)  { Base64.strict_encode64(payload) }

    it "верифікує підпис, зрізає конверт і маркує батч атестованим" do
      described_class.new.perform(encoded, "10.0.0.1", gateway.uid)

      expect(TelemetryUnpackerService).to have_received(:call)
        .with(anything, gateway.id, gateway_attested: true, qatt_envelope_sha256: Digest::SHA256.digest(payload),
                                    received_at: nil)
    end

    it "ставить gateways.last_attested_at" do
      expect { described_class.new.perform(encoded, "10.0.0.1", gateway.uid) }
        .to change { gateway.reload.last_attested_at }.from(nil)
    end

    # [ARCH.59] Поруч стоїть `last_seen_at` моментом прийому, і порада правила на підпис звіряє саме цю мітку: штамп
    # часом обробки показував би після відмови бази свіжий підпис Королеви, якої давно не чути.
    it "штампує last_attested_at моментом прийому, а запізнілий батч свіжішої мітки назад не рухає" do
      received = 5.hours.ago.utc.change(usec: 0)
      described_class.new.perform(encoded, "10.0.0.1", gateway.uid, received.iso8601)
      expect(gateway.reload.last_attested_at).to eq(received)

      fresher = 1.hour.ago.change(usec: 0)
      gateway.update_column(:last_attested_at, fresher)
      late = build_signed_payload(seed_hex: keypair[:seed_hex], uid: gateway.uid, iv_ct: iv_ct, seq: 8)
      described_class.new.perform(Base64.strict_encode64(late), "10.0.0.1", gateway.uid, received.iso8601)
      expect(gateway.reload.last_attested_at).to eq(fresher)
    end

    it "[ARCH.54] енкʼює пульс з ПІДПИСАНОГО health-блоку (byte-parity з wire)" do
      allow(GatewayTelemetryWorker).to receive(:perform_async)

      described_class.new.perform(encoded, "10.0.0.1", gateway.uid)

      expect(GatewayTelemetryWorker).to have_received(:perform_async).with(
        gateway.uid,
        hash_including(
          "uptime_min" => 5310, "cifo_fill" => 42, "lora_rx_drops" => 3,
          "coap_fail_count" => 1, "cellular_signal_csq" => 17, "flags" => 0
        ),
        kind_of(String) # [ARCH.59 лік 2] момент прийому третім аргументом
      )
    end

    it "[ARCH.54] csq-сентинель 0xFF → nil (модем не відповів — не брешемо нулем)" do
      hb = build_signed_payload(
        seed_hex: keypair[:seed_hex], uid: gateway.uid, iv_ct: iv_ct,
        health: golden_health.merge(csq: 0xFF)
      )
      allow(GatewayTelemetryWorker).to receive(:perform_async)

      described_class.new.perform(Base64.strict_encode64(hb), "10.0.0.1", gateway.uid)

      expect(GatewayTelemetryWorker).to have_received(:perform_async).with(
        gateway.uid, hash_including("cellular_signal_csq" => nil), kind_of(String)
      )
    end

    it "[ARCH.54] empty-flush heartbeat (ct=0) верифікується і несе пульс" do
      iv_only = OpenSSL::Random.random_bytes(16)
      hb = build_signed_payload(seed_hex: keypair[:seed_hex], uid: gateway.uid, iv_ct: iv_only)
      allow(GatewayTelemetryWorker).to receive(:perform_async)
        .with(gateway.uid, hash_including("uptime_min" => 5310), kind_of(String))

      described_class.new.perform(Base64.strict_encode64(hb), "10.0.0.1", gateway.uid)

      expect(GatewayTelemetryWorker).to have_received(:perform_async)
        .with(gateway.uid, hash_including("uptime_min" => 5310), kind_of(String))
      expect(gateway.reload.last_attested_at).to be_present
    end

    # [FW.2] Повний CCM-кеш їде кількома конвертами одного флашу (`Queen_Send_Batch`): seq, IV і підпис у кожного свої, а
    # лічильники Королеви ті самі. Тож другий конверт — не повтор першого, а його пульс — не друга подія.
    describe "два конверти одного флашу" do
      let(:frames) do
        %w[0000ABCD 0000ABCE].map do |did|
          key = create(:hardware_key, device_uid: create(:tree, did: "SNET-#{did}", cluster: cluster).did, aes_key_hex: SecureRandom.hex(16).upcase)
          build_ccm_chunk(did_hex: did, key: key.binary_key, rssi: -70, vcap: 3300, temp: 20, dt: 100, status: 0, ttl: 3)
        end
      end
      # Пес поклав Королеву ще до попереднього пульсу, антена квола, а провалів до порога бракує двох.
      let(:health) { ccm_health.merge(uptime_min: 65, csq: 3, coap_fail: 8, flags: GatewayTelemetryLog::HFLAG_CCM_ERA | 0x80) }

      before do
        ENV["TELEMETRY_CCM_ENABLED"] = "true" # cleanup: глобальний ENV-snapshot у rails_helper
        allow(TelemetryUnpackerService).to receive(:call).and_call_original
      end

      # Мітка прийому має крок секунди: конверти приходять під однією міткою або під сусідніми.
      [ 0, 1 ].each do |gap|
        it "лягають обидва, а провалів, ребутів і тривог від цього не більшає (мітки прийому різняться на #{gap} с)" do
          received = Time.current.utc.change(usec: 0)
          create(:gateway_telemetry_log, gateway: gateway, created_at: received - 1.hour, uptime_min: 5, health_flags: health[:flags])

          frames.each_with_index do |frame, index|
            envelope = build_signed_payload(seed_hex: keypair[:seed_hex], uid: gateway.uid, seq: 7 + index, health: health,
                                            iv_ct: encrypt_body(frame, key_record.binary_key))
            described_class.new.perform(Base64.strict_encode64(envelope), "10.0.0.1", gateway.uid, (received + (index * gap)).iso8601)
          end
          GatewayTelemetryWorker.drain

          expect(TelemetryLog.count).to eq(2)
          expect(QattEnvelope.where.not(unpacked_at: nil).count).to eq(2)
          expect(gateway.gateway_telemetry_logs.where(created_at: received..).map(&:failed_flushes_last_day)).to eq([ 8, 8 ])
          expect(EwsAlert.pluck(:message_key)).to eq([ "gateway_weak_signal" ])
        end
      end
    end

    # 🔴 [ARCH.75] Постановка пульсу — похід у Redis ДО розпакування, і саме на підписаному, тобто польовому, шляху. Її
    # збій валив джобу раніше, ніж пожежний кадр прочитано, а ретрай OSS лежить у тому самому Redis: батч гинув із сиреною.
    describe "Redis відмовив у мить постановки пульсу" do
      let(:tree) { create(:tree, did: "SNET-0000ABCD", cluster: cluster) }
      let(:tree_key) { create(:hardware_key, device_uid: tree.did, aes_key_hex: SecureRandom.hex(16).upcase) }
      let(:fire_batch) do
        frame = build_ccm_chunk(did_hex: "0000ABCD", key: tree_key.binary_key, rssi: -70, vcap: 3300, temp: 85,
                                dt: 100, status: 0, ttl: 3, fc: 7)
        Base64.strict_encode64(build_signed_payload(seed_hex: keypair[:seed_hex], uid: gateway.uid, health: ccm_health,
                                                    iv_ct: encrypt_body(frame, key_record.binary_key)))
      end

      before do
        ENV["TELEMETRY_CCM_ENABLED"] = "true" # cleanup: глобальний ENV-snapshot у rails_helper
        allow(TelemetryUnpackerService).to receive(:call).and_call_original
        allow(SilkenNet::SentryReport).to receive(:capture)
        create(:actuator, :fire_siren, gateway: gateway)
      end

      it "підписаний пожежний батч усе одно лягає й замовляє сирену, а втрату пульсу видно" do
        allow(GatewayTelemetryWorker).to receive(:perform_async).and_raise(RedisClient::CannotConnectError, "connection refused")

        described_class.new.perform(fire_batch, "10.0.0.1", gateway.uid, Time.current.utc.iso8601)

        expect(TelemetryLog.count).to eq(1)
        expect(ActuatorCommand.sole.command_payload).to eq("ACTIVATE_SIREN")
        expect(SilkenNet::SentryReport).to have_received(:capture)
          .with(an_instance_of(RedisClient::CannotConnectError), extra: { gateway_uid: gateway.uid })
      end

      # Дзеркало: rescue вузький — чужий збій постановки лишається гучним, а не «втраченим пульсом».
      it "інший збій постановки летить далі" do
        allow(GatewayTelemetryWorker).to receive(:perform_async).and_raise(NoMethodError, "undefined method")

        expect { described_class.new.perform(fire_batch, "10.0.0.1", gateway.uid, Time.current.utc.iso8601) }
          .to raise_error(NoMethodError)
      end
    end

    it "[ARCH.54] пульс НЕ енкʼюється без валідного підпису (masking закрито)" do
      tampered = payload.dup
      tampered.setbyte(12, tampered.getbyte(12) ^ 0x01) # байт усередині health
      allow(GatewayTelemetryWorker).to receive(:perform_async)

      described_class.new.perform(Base64.strict_encode64(tampered), "10.0.0.1", gateway.uid)

      expect(GatewayTelemetryWorker).not_to have_received(:perform_async)
    end

    it "передає сервісу РІВНО legacy-байти [IV][ct] (конверт зрізано)" do
      decrypted = nil
      allow(TelemetryUnpackerService).to receive(:call) do |data, _id, **|
        decrypted = data
        committed_summary
      end

      described_class.new.perform(encoded, "10.0.0.1", gateway.uid)

      expect(decrypted).to start_with(raw_data)
    end

    it "відкидає підроблений ciphertext (bad signature) без retry" do
      tampered = payload.dup
      tampered.setbyte(20, tampered.getbyte(20) ^ 0x01) # байт усередині IV/ct
      described_class.new.perform(Base64.strict_encode64(tampered), "10.0.0.1", gateway.uid)

      expect(TelemetryUnpackerService).not_to have_received(:call)
    end

    # 🔴 [ARCH.109 · UI.7] Живість шлюзу штампує ДОКАЗ — чинний підпис, — а не сам факт датаграми.
    it "підроблений підпис не штампує живості й не переписує IP" do
      silent_since = 1.day.ago.change(usec: 0)
      gateway.update_column(:last_seen_at, silent_since)
      tampered = payload.dup
      tampered.setbyte(20, tampered.getbyte(20) ^ 0x01)

      described_class.new.perform(Base64.strict_encode64(tampered), "203.0.113.7", gateway.uid)

      expect(gateway.reload).to have_attributes(last_seen_at: silent_since, ip_address: "10.0.0.1")
    end

    # Дзеркало: heartbeat рядків не несе, тож доказом живості є сам підпис — і штамп стоїть моментом прийому.
    it "чинний heartbeat штампує живість моментом прийому й оновлює IP, хоч жодного рядка не ліг" do
      received = 4.minutes.ago.utc.change(usec: 0)
      gateway.update_column(:last_seen_at, 1.day.ago)
      heartbeat = build_signed_payload(seed_hex: keypair[:seed_hex], uid: gateway.uid, iv_ct: OpenSSL::Random.random_bytes(16))
      allow(GatewayTelemetryWorker).to receive(:perform_async)

      described_class.new.perform(Base64.strict_encode64(heartbeat), "10.0.0.9", gateway.uid, received.iso8601)

      expect(gateway.reload).to have_attributes(last_seen_at: received, ip_address: "10.0.0.9")
    end

    # Повтор несе чинний підпис, але вчорашнього голосу: штамп мусить стояти ПІСЛЯ nonce, а не після самої перевірки.
    it "повтор підписаного батча не штампує живості й не переписує IP" do
      described_class.new.perform(encoded, "10.0.0.1", gateway.uid)
      silent_since = 1.day.ago.change(usec: 0)
      gateway.update_column(:last_seen_at, silent_since)

      described_class.new.perform(encoded, "203.0.113.7", gateway.uid)

      expect(gateway.reload).to have_attributes(last_seen_at: silent_since, ip_address: "10.0.0.1")
    end

    # 🔴 [ARCH.109] Nonce живе QATT_NONCE_TTL, а heartbeat не зберігається, тож перехоплений і повторений після строку він
    # проходить перевірку вдруге. Про «зараз» каже лише підписаний час — старий живості не доводить.
    describe "старий підписаний час" do
      let(:silent_since) { 40.days.ago.change(usec: 0) }

      def heartbeat(ts)
        Base64.strict_encode64(
          build_signed_payload(seed_hex: keypair[:seed_hex], uid: gateway.uid, iv_ct: OpenSSL::Random.random_bytes(16), ts: ts.to_i)
        )
      end

      # Дверей двоє: сам воркер і пульс, бо `GatewayTelemetryWorker` штампує живість власним `mark_seen!`.
      it "не оживляє Королеви жодними дверима: ні штампом, ні IP, ні пульсом, ні last_attested_at" do
        gateway.update_column(:last_seen_at, silent_since)

        described_class.new.perform(heartbeat(31.days.ago), "203.0.113.7", gateway.uid, Time.current.utc.iso8601)
        GatewayTelemetryWorker.drain

        expect(gateway.reload).to have_attributes(last_seen_at: silent_since, ip_address: "10.0.0.1", last_attested_at: nil)
        expect(GatewayTelemetryLog.count).to eq(0)
      end

      # Межа — строк nonce мінус доба; нуль («Королева ще не чула нашого часу», 03_02 §5а) старим не є.
      it "судить межу з обох боків, а нуль лишає доказом" do
        limit = described_class::QATT_NONCE_TTL - 1.day
        revived = [ 0, (limit - 1.hour).ago, (limit + 1.hour).ago ].map do |ts|
          gateway.update_column(:last_seen_at, silent_since)
          described_class.new.perform(heartbeat(ts), "10.0.0.1", gateway.uid)
          gateway.reload.last_seen_at > silent_since
        end

        expect(revived).to eq([ true, true, false ])
      end

      # Підпис при цьому чинний: рядки батча лишаються атестованими, з доказом-конвертом.
      it "батча не відкидає — рядки йдуть як атестовані" do
        old = build_signed_payload(seed_hex: keypair[:seed_hex], uid: gateway.uid, iv_ct: iv_ct, ts: 31.days.ago.to_i)
        gateway.update_column(:last_seen_at, silent_since)

        described_class.new.perform(Base64.strict_encode64(old), "10.0.0.1", gateway.uid)

        expect(TelemetryUnpackerService).to have_received(:call)
          .with(anything, gateway.id, hash_including(gateway_attested: true, qatt_envelope_sha256: Digest::SHA256.digest(old)))
        expect(gateway.reload.last_seen_at).to eq(silent_since)
      end
    end

    # [ARCH.75] Мовчазну Королеву підпис повертає в стрій ДО розпакування: сповіщення кадрів цього ж батча
    # питають її стан (протокол відмовляє `faulty`), тож повернення після них спізнилось би на цілу пожежу.
    it "повертає мовчазну Королеву в стрій до розпакування батча" do
      gateway.update_columns(state: Gateway.states[:faulty], last_seen_at: 2.hours.ago)
      state_at_unpack = nil
      allow(TelemetryUnpackerService).to receive(:call) { state_at_unpack = gateway.reload.state; committed_summary }

      described_class.new.perform(encoded, "10.0.0.1", gateway.uid)

      expect(state_at_unpack).to eq("idle")
    end

    it "відкидає replay того самого підписаного батча (nonce)" do
      described_class.new.perform(encoded, "10.0.0.1", gateway.uid)
      described_class.new.perform(encoded, "10.0.0.1", gateway.uid)

      expect(TelemetryUnpackerService).to have_received(:call).once
    end

    # ⚖️ [FW.66 (Б) · S8b] Конверт атестованого батча — доказ листа v2: зберігається до розпакування.
    describe "збереження конверта [S8b]" do
      it "зберігає підписаний конверт зі знімком ключа, що його перевірив" do
        described_class.new.perform(encoded, "10.0.0.1", gateway.uid)

        expect(QattEnvelope.find_by!(sha256: Digest::SHA256.digest(payload)))
          .to have_attributes(gateway_id: gateway.id, gateway_uid: gateway.uid, envelope: payload,
                              public_key_hex: keypair[:public_key_hex].downcase)
      end

      # Nonce живе QATT_NONCE_TTL, конверт — назавжди; з бандла аудитора його відтворять байт у байт.
      it "повтор конверта після вікна nonce — відмова, бо конверт уже збережено" do
        described_class.new.perform(encoded, "10.0.0.1", gateway.uid)
        nonce = Kredis.namespaced_key("qatt_nonce:#{Digest::SHA256.hexdigest(payload.byteslice(-64, 64))}")
        Kredis.redis(config: :shared).del(nonce)

        described_class.new.perform(encoded, "10.0.0.1", gateway.uid)

        expect(TelemetryUnpackerService).to have_received(:call).once
        expect(QattEnvelope.count).to eq(1)
      end

      # NULL-хеш на рядку мусить означати «не атестовано», а не «атестовано без доказу».
      it "конверт, що вже належить іншій Королеві, — батч іде як L0 без хеша" do
        QattEnvelope.record!(envelope: payload, gateway: create(:gateway), public_key_hex: "ab" * 32, received_at: Time.current)

        described_class.new.perform(encoded, "10.0.0.1", gateway.uid)

        expect(TelemetryUnpackerService).to have_received(:call)
          .with(anything, gateway.id, gateway_attested: false, qatt_envelope_sha256: nil, received_at: nil)
      end

      # Усі кадри відкинуто (шум, чужий DID, MIC) — батч «розпакованим» не є. Збій бази сюди не доходить:
      # його піднімає сам розпакувальник (приклад «збій бази в чанку» нижче).
      it "батч, з якого не закомічено жодного рядка, лишається нерозпакованим" do
        allow(TelemetryUnpackerService).to receive(:call)
          .and_return(TelemetryUnpackerService::Summary.new(records: 3, committed: 0, statuses: {}, panics: 0))

        described_class.new.perform(encoded, "10.0.0.1", gateway.uid)

        expect(QattEnvelope.sole.unpacked_at).to be_nil
      end

      it "heartbeat не зберігається — на нього не посилається жоден рядок" do
        heartbeat = build_signed_payload(seed_hex: keypair[:seed_hex], uid: gateway.uid, iv_ct: OpenSSL::Random.random_bytes(16))
        allow(GatewayTelemetryWorker).to receive(:perform_async)

        expect { described_class.new.perform(Base64.strict_encode64(heartbeat), "10.0.0.1", gateway.uid) }
          .not_to change(QattEnvelope, :count)
      end
    end

    it "блокує replay через Postgres-фолбек при відмові Redis [SEC.39]" do
      allow(Kredis).to receive(:redis).and_raise(Redis::BaseConnectionError, "Connection refused")
      allow(SilkenNet::Metrics::QATT_NONCE_FALLBACK_TOTAL).to receive(:increment)

      described_class.new.perform(encoded, "10.0.0.1", gateway.uid)
      described_class.new.perform(encoded, "10.0.0.1", gateway.uid)

      expect(TelemetryUnpackerService).to have_received(:call).once
      expect(SilkenNet::Metrics::QATT_NONCE_FALLBACK_TOTAL).to have_received(:increment).twice
    end

    # 🔴 [SEC.39, ⚖️ founder 2026-10-24] Упали обидва сховища — ретрай, не «повтор»: батч,
    # який Королева вже звільнила з кешу, губити не можна, а приймати без nonce — пустити повтор.
    it "retries the batch when Redis and the Postgres fallback are both down" do
      allow(Kredis).to receive(:redis).and_raise(Redis::BaseConnectionError, "Connection refused")
      allow(SilkenNet::Metrics::QATT_NONCE_FALLBACK_TOTAL).to receive(:increment)
      allow(ReplayNonce).to receive(:claim!).and_raise(ActiveRecord::ConnectionNotEstablished)

      expect { described_class.new.perform(encoded, "10.0.0.1", gateway.uid) }
        .to raise_error(ActiveRecord::ConnectionNotEstablished)
      expect(TelemetryUnpackerService).not_to have_received(:call)
    end

    # ⛔ Дзеркало: ПІСЛЯ успішного unpack raise заборонений — ретрай дав би resume → подвійний
    # unpack. Тож збій done-маркера фолбеку лише логується.
    it "does not raise when the fallback done-marker fails after a successful unpack" do
      allow(Kredis).to receive(:redis).and_raise(Redis::BaseConnectionError, "Connection refused")
      allow(SilkenNet::Metrics::QATT_NONCE_FALLBACK_TOTAL).to receive(:increment)
      allow(ReplayNonce).to receive(:finalize!).and_raise(ActiveRecord::ConnectionNotEstablished)

      expect { described_class.new.perform(encoded, "10.0.0.1", gateway.uid) }.not_to raise_error
      expect(TelemetryUnpackerService).to have_received(:call).once
    end

    it "відкидає конверт невідомої/retired версії (чесний drop, гучна метрика)" do
      # 0x01 = вилучений v1 (без health): та сама довжина, що v2 бути не може —
      # але version-гейт ріже ДО будь-якої розкладки; 0x03 = майбутнє.
      [ 0x01, 0x03 ].each do |ver|
        bad = build_signed_payload(seed_hex: keypair[:seed_hex], uid: gateway.uid, iv_ct: iv_ct, version: ver)
        described_class.new.perform(Base64.strict_encode64(bad), "10.0.0.1", gateway.uid)
      end

      expect(TelemetryUnpackerService).not_to have_received(:call)
    end

    it "не дає сплайснути батч у URI іншого шлюзу (UID вшито в підпис)" do
      other = create(:gateway, cluster: cluster, ip_address: "10.0.0.2")
      create(:hardware_key, device_uid: other.uid,
                            ed25519_public_key_hex: keypair[:public_key_hex])

      described_class.new.perform(encoded, "10.0.0.2", other.uid)

      expect(TelemetryUnpackerService).not_to have_received(:call)
    end

    context "when pubkey не зареєстровано" do
      before { key_record.update!(ed25519_public_key_hex: nil) }

      it "обробляє як L0 (gateway_attested: false), не караючи телеметрію" do
        described_class.new.perform(encoded, "10.0.0.1", gateway.uid)

        expect(TelemetryUnpackerService).to have_received(:call)
          .with(anything, gateway.id, gateway_attested: false, qatt_envelope_sha256: nil, received_at: nil)
      end

      it "не ставить last_attested_at" do
        described_class.new.perform(encoded, "10.0.0.1", gateway.uid)
        expect(gateway.reload.last_attested_at).to be_nil
      end

      # 🔴 [ARCH.109] Без ключа звірити нема з чим, тож сюди доходять будь-які байти потрібної довжини. Доказом живості
      # лишається рядок — а зі сміття він не лягає.
      it "не штампує живості й не переписує IP самим фактом конверта" do
        allow(TelemetryUnpackerService).to receive(:call).and_call_original
        silent_since = 1.day.ago.change(usec: 0)
        gateway.update_column(:last_seen_at, silent_since)
        junk = OpenSSL::Random.random_bytes(described_class::QATT_MIN_SIZE + 16)

        described_class.new.perform(Base64.strict_encode64(junk), "203.0.113.7", gateway.uid)

        expect(gateway.reload).to have_attributes(last_seen_at: silent_since, ip_address: "10.0.0.1")
      end
    end

    it "битий ЗБЕРЕЖЕНИЙ pubkey (misprovisioning) → L0, не drop" do
      # update_column обходить length-валідацію моделі — симулюємо битий стан
      key_record.update_column(:ed25519_public_key_hex, "deadbeef")

      described_class.new.perform(encoded, "10.0.0.1", gateway.uid)

      expect(TelemetryUnpackerService).to have_received(:call)
        .with(anything, gateway.id, gateway_attested: false, qatt_envelope_sha256: nil, received_at: nil)
    end

    # Двофазний owner-nonce (crash-window, патерн ARCH.45): claim(jid) ДО
    # unpack, finalize("done") ПІСЛЯ. Crash-retry (той самий jid) = resume;
    # чужий jid / "done" / легасі "1" = replay.
    describe "двофазний owner-nonce (crash-window)" do
      let(:worker_jid) { "a" * 24 }

      def perform_with_jid(jid, body = encoded)
        worker = described_class.new
        worker.jid = jid
        worker.perform(body, "10.0.0.1", gateway.uid)
      end

      def unpacker_raises_once!
        calls = 0
        allow(TelemetryUnpackerService).to receive(:call) do
          calls += 1
          raise ActiveRecord::ConnectionTimeoutError, "crash mid-unpack" if calls == 1

          committed_summary
        end
      end

      it "crash до unpack → retry тим самим jid → resume: батч НЕ втрачено" do
        unpacker_raises_once!
        allow(SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL).to receive(:increment)

        expect { perform_with_jid(worker_jid) }.to raise_error(ActiveRecord::ConnectionTimeoutError)
        perform_with_jid(worker_jid)

        expect(TelemetryUnpackerService).to have_received(:call).twice
        expect(gateway.reload.last_attested_at).to be_present
        expect(SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL)
          .not_to have_received(:increment).with(labels: { status: "attest_replay" })
      end

      # Пульс стає в чергу ДО розпакування, тож кожен повтор батча ставив його знову: десяток однакових рядків, і
      # години старий із них ставав «останнім» для гарда ери OTA.
      it "повтор батча не множить пульсу Королеви" do
        unpacker_raises_once!
        allow(GatewayTelemetryWorker).to receive(:perform_async)

        expect { perform_with_jid(worker_jid) }.to raise_error(ActiveRecord::ConnectionTimeoutError)
        perform_with_jid(worker_jid)

        expect(GatewayTelemetryWorker).to have_received(:perform_async).once
      end

      # Порядок несучий: повтор приходить уже як `:resumed` і пульсу не ставить, тож він мусить стати в чергу ДО
      # першого запису в базу після claim.
      it "збій запису одразу після claim не лишає батч без пульсу" do
        allow(GatewayTelemetryWorker).to receive(:perform_async)
        failures = [ true ]
        allow(Gateway).to receive(:where).and_wrap_original do |where, *args, **conditions|
          raise ActiveRecord::ConnectionFailed, "server closed the connection" if conditions.key?(:id) && failures.shift

          where.call(*args, **conditions)
        end

        expect { perform_with_jid(worker_jid) }.to raise_error(ActiveRecord::ConnectionFailed)
        perform_with_jid(worker_jid)

        expect(GatewayTelemetryWorker).to have_received(:perform_async).once
        expect(gateway.reload.last_attested_at).to be_present
      end

      # Рядки вже лягли, а ECB дедупу не має: повтор заради позначки конверта подвоїв би їх. Nonce однаково стає
      # "done", тож чужий повтор цей батч не відчинить. На CCM повтор законний — кадри відкине вікно.
      it "збій бази ПІСЛЯ розпакування ECB-батча не повертає його на повтор" do
        unpacked = false
        allow(TelemetryUnpackerService).to receive(:call) { unpacked = true; committed_summary }
        allow(QattEnvelope).to receive(:where).and_wrap_original do |where, **conditions|
          raise ActiveRecord::ConnectionFailed, "server closed the connection" if unpacked

          where.call(**conditions)
        end

        expect { perform_with_jid(worker_jid) }.not_to raise_error

        unpacked = false
        perform_with_jid(worker_jid)
        expect(TelemetryUnpackerService).to have_received(:call).once # другий прохід — повтор за "done"
      end

      # Повтор тим самим jid приходить як `:resumed` і пульсу вже не ставить: збій бази МІЖ claim і пульсом губив його.
      it "збій бази до розпакування пульсу батча не губить" do
        refusals = 1
        allow(QattEnvelope).to receive(:where).and_wrap_original do |where, **conditions|
          raise ActiveRecord::ConnectionFailed, "server closed the connection" if (refusals -= 1) >= 0

          where.call(**conditions)
        end
        allow(GatewayTelemetryWorker).to receive(:perform_async)

        expect { perform_with_jid(worker_jid) }.to raise_error(ActiveRecord::ConnectionFailed)
        perform_with_jid(worker_jid)
        expect(GatewayTelemetryWorker).to have_received(:perform_async).once
      end

      # Хай що впало, не лише база: `LOADING` після рестарту Redis — не обрив зʼєднання, і фолбек його не ловить.
      it "так само не повертає ECB-батча на повтор через будь-який інший збій хвоста, а CCM — повертає" do
        allow_any_instance_of(described_class).to receive(:finalize_qatt_nonce!)
          .and_raise(Redis::CommandError, "LOADING Redis is loading the dataset in memory")
        allow(SilkenNet::SentryReport).to receive(:capture)

        expect { perform_with_jid(worker_jid) }.not_to raise_error
        expect(SilkenNet::SentryReport).to have_received(:capture).with(an_instance_of(Redis::CommandError))

        ENV["TELEMETRY_CCM_ENABLED"] = "true" # cleanup: глобальний ENV-snapshot у rails_helper
        ccm = build_signed_payload(seed_hex: keypair[:seed_hex], uid: gateway.uid, iv_ct: iv_ct, health: ccm_health)
        expect { perform_with_jid(worker_jid, Base64.strict_encode64(ccm)) }.to raise_error(Redis::CommandError)
      end

      # 🔴 Справжній розпакувальник, не стаб: «crash mid-unpack» вище виймає виняток ЗОВНІ, а збій бази народжується
      # в чанку, де його ловив broad rescue. Джоба рапортувала успіх, nonce ставав "done", і кадр, якого Королева
      # вже не тримає, не ліг би ніколи — ні ретраєм (його немає), ні повторною доставкою (відмова як replay).
      it "збій бази в чанку → ретрай, а не «успіх»: nonce лишається за джобою, і кадр лягає" do
        ENV["TELEMETRY_CCM_ENABLED"] = "true" # cleanup: глобальний ENV-snapshot у rails_helper
        allow(TelemetryUnpackerService).to receive(:call).and_call_original
        tree_key = create(:hardware_key, device_uid: create(:tree, did: "SNET-0000ABCD").did, aes_key_hex: SecureRandom.hex(16).upcase)
        frame = build_ccm_chunk(did_hex: "0000ABCD", key: tree_key.binary_key, rssi: -70, vcap: 3300, temp: 20,
                                dt: 100, status: 0, ttl: 3, fc: 7)
        batch = Base64.strict_encode64(
          build_signed_payload(seed_hex: keypair[:seed_hex], uid: gateway.uid, health: ccm_health,
                               iv_ct: encrypt_body(frame, key_record.binary_key))
        )
        outage = true
        allow(CcmReplayWindow).to receive(:admit!).and_wrap_original do |admit, **args|
          raise ActiveRecord::ConnectionFailed, "server closed the connection unexpectedly" if outage

          admit.call(**args)
        end

        expect { perform_with_jid(worker_jid, batch) }.to raise_error(ActiveRecord::ConnectionFailed)
        outage = false
        expect { perform_with_jid(worker_jid, batch) }.to change(TelemetryLog, :count).by(1)
        expect(QattEnvelope.sole.unpacked_at).to be_present
      end

      # Рядки лягли, а джоба впала ПІСЛЯ них: ретраю лишаються самі дублі. Лічений за проходом, конверт ставав би
      # «нерозпакованим» назавжди, і довговічний блок повтору [S8b] на ньому не діяв би.
      it "ретрай, якому лишились самі дублі, все одно позначає конверт розпакованим" do
        ENV["TELEMETRY_CCM_ENABLED"] = "true" # cleanup: глобальний ENV-snapshot у rails_helper
        tree_key = create(:hardware_key, device_uid: create(:tree, did: "SNET-0000ABCD").did, aes_key_hex: SecureRandom.hex(16).upcase)
        frame = build_ccm_chunk(did_hex: "0000ABCD", key: tree_key.binary_key, rssi: -70, vcap: 3300, temp: 20,
                                dt: 100, status: 0, ttl: 3, fc: 7)
        batch = Base64.strict_encode64(
          build_signed_payload(seed_hex: keypair[:seed_hex], uid: gateway.uid, health: ccm_health,
                               iv_ct: encrypt_body(frame, key_record.binary_key))
        )
        outage = true
        allow(TelemetryUnpackerService).to receive(:call).and_wrap_original do |unpack, *args, **attrs|
          unpack.call(*args, **attrs).tap { raise ActiveRecord::ConnectionFailed, "server closed the connection" if outage }
        end

        expect { perform_with_jid(worker_jid, batch) }.to raise_error(ActiveRecord::ConnectionFailed)
        outage = false

        expect { perform_with_jid(worker_jid, batch) }.not_to change(TelemetryLog, :count).from(1)
        expect(QattEnvelope.sole.unpacked_at).to be_present
      end

      # [ARCH.59] Батч не вклався в `:timeout:`: Sidekiq кладе джобу назад у чергу й убиває тред посеред нього. Дедупу
      # кадрів на ECB немає, тож повтор із початку подвоював те, що лягло, а відкинутий цілком губив би решту — Королева
      # батча вже не тримає.
      describe "жорстка зупинка Sidekiq посеред батча" do
        let(:health) { golden_health }
        let(:body) do
          [ [ "0000ABCD", 100, 20 ], [ "0000ABCE", 200, 110 ], [ "0000ABCD", 300, 20 ] ]
            .map { |did, dt, temp| build_chunk(did, -70, 3300, temp, 0, dt, 0, 3) }.join
        end
        let(:keys) { %w[0000ABCD 0000ABCE].index_with { |did| create(:hardware_key, :for_tree, tree: create(:tree, did: "SNET-#{did}")).binary_key } }
        let(:batch) do
          keys
          Base64.strict_encode64(build_signed_payload(seed_hex: keypair[:seed_hex], uid: gateway.uid, health: health,
                                                      iv_ct: encrypt_body(body, key_record.binary_key)))
        end

        before { allow(TelemetryUnpackerService).to receive(:call).and_call_original }

        # Убитий тред лишає по собі рядок цього кадру й нічого після нього.
        def killed_after(delta_t, body = batch)
          dispatched = 0
          allow(AlertDispatchService).to receive(:analyze_and_trigger!).and_wrap_original do |dispatch, log, **options|
            raise Sidekiq::Shutdown if log.metabolism_s == delta_t && (dispatched += 1) == 1

            dispatch.call(log, **options)
          end
          expect { perform_with_jid(worker_jid, body) }.to raise_error(Sidekiq::Shutdown)
        end

        # Середній кадр — пожежа: тред убито між його рядком і тривогою.
        it "повтор дотискає лише записи, що не лягли, і тривогу обірваного кадру, а ланцюга Лоренца вдруге не крокує" do
          killed_after(200)
          perform_with_jid(worker_jid, batch)

          rows = TelemetryLog.order(:id)
          expect(rows.pluck(:metabolism_s)).to eq([ 100, 200, 300 ])
          expect(rows.pluck(:cold_start_flag)).to eq([ true, true, false ])
          expect(EwsAlert.alert_type_fire_detected.sole.tree.did).to eq("SNET-0000ABCE")
          expect(QattEnvelope.sole.unpacked_at).to be_present
        end

        # Нема чого дотискати — але конверт мусить стати розпакованим: інакше його повтор після строку nonce ліг би ще раз.
        it "ліг увесь — повтор не пише нічого, а конверт позначає розпакованим" do
          killed_after(300)
          perform_with_jid(worker_jid, batch)

          expect(TelemetryLog.order(:id).pluck(:metabolism_s)).to eq([ 100, 200, 300 ])
          expect(QattEnvelope.sole.unpacked_at).to be_present
        end

        # Індексу за хешем конверта немає, тож запит без дерев читає телеметрію всього місяця — найпершою чергою й саме тоді,
        # коли база щойно ожила.
        it "повтор питає телеметрію лише про дерева батча" do
          killed_after(200)
          queries = []
          reader = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?('FROM "telemetry_logs"') }
          ActiveSupport::Notifications.subscribed(reader, "sql.active_record") { perform_with_jid(worker_jid, batch) }

          expect(queries).to include(a_string_including('"qatt_envelope_sha256" = ')) # ліхтар: рядки конверта таки шукали
          expect(queries).to all(match(/"telemetry_logs"\."tree_id" (=|IN) /))
        end

        # Перший прохід убито ще до трансляції, тож рядок стрічки про цей конверт один — і про все, що лягло, а не про рештки.
        describe "рядок стрічки" do
          let(:body) do
            build_panic_chunk("0000ABCD", 7) + build_chunk("0000ABCE", -70, 3300, 20, 0, 200, 0b00100001, 3) +
              build_chunk("0000ABCD", -70, 3300, 20, 0, 300, 0, 3)
          end

          { 200 => "частина батча ще не лягла", 300 => "ліг увесь батч" }.each do |delta_t, landed|
            it "каже про конверт цілком — #{landed}" do
              lines = []
              allow(Telemetry::BatchSummary).to receive(:new).and_wrap_original { |line, **parts| lines << parts[:summary]; line.call(**parts) }

              killed_after(delta_t)
              perform_with_jid(worker_jid, batch)

              expect(lines.sole).to have_attributes(records: 3, committed: 3, statuses: { homeostasis: 2, stress: 1 }, panics: 1)
            end
          end
        end

        # 🔴 Тред убито між тривогою і наказом: тривога вже в базі, тож повтор упізнає її сам — і мусить домовити сирену. На ECB
        # кадр номера не має, і від повтору її ховала тиша типу, поставлена ДО наказу.
        shared_examples "сирена, обірвана між тривогою й наказом" do
          let!(:burning) { keys && Tree.find_by!(did: "SNET-0000ABCE") }

          before { create(:actuator, :fire_siren, gateway: create(:gateway, cluster: burning.cluster)) }

          { "першого вогню" => false, "нового вогню при незакритій старій тривозі" => true }.each do |fire, reopened|
            it "лунає з повтору — #{fire}" do
              create(:ews_alert, :fire, cluster: burning.cluster, tree: burning, created_at: 30.days.ago) if reopened
              kills = 1
              allow(EmergencyResponseService).to receive(:call).and_wrap_original do |respond, alert, **since|
                raise Sidekiq::Shutdown if alert.alert_type_fire_detected? && (kills -= 1) >= 0

                respond.call(alert, **since)
              end
              expect { perform_with_jid(worker_jid, batch) }.to raise_error(Sidekiq::Shutdown)
              alert = burning.ews_alerts.alert_type_fire_detected.sole # ліхтар: про вогонь уже сказано, а наказу немає
              expect(alert.message_key).to eq(reopened ? "fire_recurred" : "fire_detected")
              expect(ActuatorCommand.count).to eq(0)

              perform_with_jid(worker_jid, batch)

              expect(ActuatorCommand.sole).to have_attributes(command_payload: "ACTIVATE_SIREN", ews_alert: alert)
            end
          end
        end

        it_behaves_like "сирена, обірвана між тривогою й наказом"

        # Рядка вікно повтору вдруге не пустить — але разом із дублем відкинуло б і кадр, чиєї тривоги ніхто не підняв.
        describe "на CCM" do
          let(:health) { ccm_health }
          let(:body) do
            [ [ "0000ABCD", 100, 20, 1 ], [ "0000ABCE", 200, 110, 1 ], [ "0000ABCD", 300, 20, 2 ] ].map { |did, dt, temp, fc|
              build_ccm_chunk(did_hex: did, key: keys.fetch(did), rssi: -70, vcap: 3300, temp: temp, dt: dt, status: 0, ttl: 3, fc: fc, fw_report7: 0x82)
            }.join
          end

          before { ENV["TELEMETRY_CCM_ENABLED"] = "true" } # cleanup: глобальний ENV-snapshot у rails_helper

          def alerts_of(did) = EwsAlert.where(tree: Tree.find_by(did: "SNET-#{did}"))

          it_behaves_like "сирена, обірвана між тривогою й наказом"

          it "повтор піднімає тривоги обірваного кадру — і з номером прошивки, як його дозволяє прочитати дріт" do
            killed_after(200)
            perform_with_jid(worker_jid, batch)

            expect(TelemetryLog.order(:id).pluck(:metabolism_s)).to eq([ 100, 200, 300 ])
            expect(alerts_of("0000ABCE").pluck(:alert_type)).to contain_exactly("fire_detected", "firmware_reverted")
            expect(alerts_of("0000ABCE").find_by(alert_type: :firmware_reverted).message_params["burned_version"]).to eq("2 (mod 128)")
          end

          it "те саме, коли між рядком і тривогою лягла база" do
            outage = nil
            down = -> { raise ActiveRecord::ConnectionFailed, "server closed the connection unexpectedly" if outage }
            allow(AlertDispatchService).to receive(:analyze_and_trigger!).and_wrap_original do |dispatch, log, **options|
              outage = true if outage.nil? && log.metabolism_s == 200
              down.call
              dispatch.call(log, **options)
            end
            allow(CcmReplayWindow).to receive(:admit!).and_wrap_original { |admit, **frame| down.call; admit.call(**frame) }

            expect { perform_with_jid(worker_jid, batch) }.to raise_error(ActiveRecord::ConnectionFailed)
            outage = false
            perform_with_jid(worker_jid, batch)

            expect(alerts_of("0000ABCE").alert_type_fire_detected.count).to eq(1)
          end

          # Обірваний повтор устиг докласти решту — і останнім став уже інший рядок.
          it "не губить її й тоді, коли обірвано і повтор" do
            killed_after(200)
            allow(TelemetryUnpackerService).to receive(:call).and_wrap_original { |unpack, *batch, **origin| unpack.call(*batch, **origin); raise Sidekiq::Shutdown }
            expect { perform_with_jid(worker_jid, batch) }.to raise_error(Sidekiq::Shutdown)
            allow(TelemetryUnpackerService).to receive(:call).and_call_original
            perform_with_jid(worker_jid, batch)

            expect(alerts_of("0000ABCE").alert_type_fire_detected.count).to eq(1)
          end

          # Бэклог кільця лягає після живого кадру: про вогонь, який той уже спростував, сирени не вмикають і на повторі.
          it "обігнаний гарячий кадр і на повторі лишається звісткою про минуле" do
            flush = lambda do |fc, dt, temp|
              chunk = build_ccm_chunk(did_hex: "0000ABCE", key: keys.fetch("0000ABCE"), rssi: -70, vcap: 3300, temp: temp, dt: dt,
                                      status: 0, ttl: 3, fc: fc)
              Base64.strict_encode64(build_signed_payload(seed_hex: keypair[:seed_hex], uid: gateway.uid, health: health,
                                                          iv_ct: encrypt_body(chunk, key_record.binary_key)))
            end
            backlog = flush.call(3, 200, 110)

            perform_with_jid("d" * 24, flush.call(9, 900, 20))
            killed_after(200, backlog)
            perform_with_jid(worker_jid, backlog)

            alert = alerts_of("0000ABCE").alert_type_fire_detected.sole
            expect(alert).to have_attributes(message_key: "fire_reported_late", message_params: include("frame" => [ 0, 3 ]))
          end

          it "збій цього суду решти кадрів не спиняє" do
            killed_after(200)
            allow(SilkenNet::SentryReport).to receive(:capture)
            allow(AlertDispatchService).to receive(:analyze_and_trigger!).and_raise(NoMethodError, "broken rule")
            perform_with_jid(worker_jid, batch)

            expect(TelemetryLog.count).to eq(3)
            expect(QattEnvelope.sole.unpacked_at).to be_present
            expect(SilkenNet::SentryReport).to have_received(:capture).with(an_instance_of(NoMethodError), any_args).at_least(:twice)
          end
        end
      end

      it "in-flight claim чужим jid → reject як replay (CoAP-ретрансміт без подвійного unpack)" do
        unpacker_raises_once!
        allow(SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL).to receive(:increment)

        expect { perform_with_jid("b" * 24) }.to raise_error(ActiveRecord::ConnectionTimeoutError)
        perform_with_jid("c" * 24)

        expect(TelemetryUnpackerService).to have_received(:call).once
        expect(SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL)
          .to have_received(:increment).with(labels: { status: "attest_replay" })
      end

      it "post-success retry того самого jid → reject (done-маркер)" do
        allow(SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL).to receive(:increment)

        perform_with_jid(worker_jid)
        perform_with_jid(worker_jid)

        expect(TelemetryUnpackerService).to have_received(:call).once
        expect(SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL)
          .to have_received(:increment).with(labels: { status: "attest_replay" })
      end

      # Регресія, спіймана на S8b: постійна перевірка повтору відкидала б і ретрай, що прийшов після
      # втрати Redis-nonce між записом конверта і фіналізацією, — а Королева батч уже звільнила.
      it "[S8b] записаний, але НЕрозпакований конверт після втрати nonce дотискається, а не відкидається" do
        unpacker_raises_once!
        expect { perform_with_jid(worker_jid) }.to raise_error(ActiveRecord::ConnectionTimeoutError)
        Kredis.redis(config: :shared).del(Kredis.namespaced_key("qatt_nonce:#{Digest::SHA256.hexdigest(payload.byteslice(-64, 64))}"))

        perform_with_jid("d" * 24)

        expect(TelemetryUnpackerService).to have_received(:call).twice
        expect(QattEnvelope.sole.unpacked_at).to be_present
      end

      it "[S8b] те саме, коли ретрай іде через Postgres-фолбек, бо Redis упав між спробами" do
        unpacker_raises_once!
        expect { perform_with_jid(worker_jid) }.to raise_error(ActiveRecord::ConnectionTimeoutError)
        allow(Kredis).to receive(:redis).and_raise(Redis::BaseConnectionError, "Connection refused")

        perform_with_jid(worker_jid)

        expect(TelemetryUnpackerService).to have_received(:call).twice
        expect(QattEnvelope.sole.unpacked_at).to be_present
      end

      it "[S8b] crash-retry не дублює конверт і передає той самий sha256" do
        unpacker_raises_once!

        expect { perform_with_jid(worker_jid) }.to raise_error(ActiveRecord::ConnectionTimeoutError)
        perform_with_jid(worker_jid)

        expect(QattEnvelope.count).to eq(1)
        expect(TelemetryUnpackerService).to have_received(:call)
          .with(anything, gateway.id, hash_including(qatt_envelope_sha256: Digest::SHA256.digest(payload))).twice
      end

      it "після успіху nonce-ключ тримає done (контракт-пін фіналізації)" do
        perform_with_jid(worker_jid)

        digest = Digest::SHA256.hexdigest(payload.byteslice(-64, 64))
        stored = Kredis.redis(config: :shared).get(Kredis.namespaced_key("qatt_nonce:#{digest}"))
        expect(stored).to eq(described_class::QATT_NONCE_DONE)
      end

      it "легасі значення 1 у Redis (rolling deploy) → reject, як до фікса" do
        digest = Digest::SHA256.hexdigest(payload.byteslice(-64, 64))
        Kredis.redis(config: :shared).set(Kredis.namespaced_key("qatt_nonce:#{digest}"), "1")
        allow(SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL).to receive(:increment)

        perform_with_jid(worker_jid)

        expect(TelemetryUnpackerService).not_to have_received(:call)
        expect(SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL)
          .to have_received(:increment).with(labels: { status: "attest_replay" })
      end

      context "when Redis лежить (degraded mode → Postgres-фолбек)" do
        before do
          allow(Kredis).to receive(:redis).and_raise(Redis::BaseConnectionError, "Connection refused")
          allow(SilkenNet::Metrics::QATT_NONCE_FALLBACK_TOTAL).to receive(:increment)
        end

        it "crash-retry тим самим jid → resume через Postgres-фолбек" do
          unpacker_raises_once!

          expect { perform_with_jid(worker_jid) }.to raise_error(ActiveRecord::ConnectionTimeoutError)
          perform_with_jid(worker_jid)

          expect(TelemetryUnpackerService).to have_received(:call).twice
        end

        it "post-success retry → done-маркер у Postgres-фолбеку → reject" do
          allow(SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL).to receive(:increment)

          perform_with_jid(worker_jid)
          perform_with_jid(worker_jid)

          expect(TelemetryUnpackerService).to have_received(:call).once
          expect(SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL)
            .to have_received(:increment).with(labels: { status: "attest_replay" })
        end
      end
    end
  end

  # 🔴 [FW.2] Прапорець ери один на всі кластери, а батчі іншої ери ще лежать у черзі й повторах (фліп, відкат, прапорець,
  # загублений у деплої). Прочитані чужою розкладкою, вони дають вигадані виміри, а решта кадрів зникає за «успіхом».
  # Біт ери підписаний разом із батчем, тож розбіжність — це повтор, а не здогад.
  describe "батч іншої ери, ніж прапорець" do
    let(:tree_key) { create(:hardware_key, device_uid: create(:tree, did: "SNET-0000ABCD").did, aes_key_hex: SecureRandom.hex(16).upcase) }
    let(:ccm_batch) do
      frame = build_ccm_chunk(did_hex: "0000ABCD", key: tree_key.binary_key, rssi: -70, vcap: 3300, temp: 20,
                              dt: 100, status: 0, ttl: 3, fc: 7)
      build_signed_payload(seed_hex: keypair[:seed_hex], uid: gateway.uid, health: ccm_health,
                           iv_ct: encrypt_body(frame, key_record.binary_key))
    end
    let(:ecb_batch) do
      build_signed_payload(seed_hex: keypair[:seed_hex], uid: gateway.uid, iv_ct: encrypt_body("ECB_BATCH", key_record.binary_key))
    end

    before { allow(TelemetryUnpackerService).to receive(:call).and_call_original }

    def perform_as(jid, payload)
      worker = described_class.new
      worker.jid = jid
      worker.perform(Base64.strict_encode64(payload), "10.0.0.1", gateway.uid)
    end

    it "лишається в повторах непрочитаним, а коли прапорець наздоганяє — лягає тим самим jid" do
      allow(GatewayTelemetryWorker).to receive(:perform_async)

      expect { perform_as("a" * 24, ccm_batch) }.to raise_error(described_class::WireEraMismatchError)
      expect(TelemetryUnpackerService).not_to have_received(:call)

      ENV["TELEMETRY_CCM_ENABLED"] = "true" # cleanup: глобальний ENV-snapshot у rails_helper
      expect { perform_as("a" * 24, ccm_batch) }.to change(TelemetryLog, :count).by(1)
      expect(GatewayTelemetryWorker).to have_received(:perform_async).once
    end

    # Королева при цьому здорова на вигляд: підпис вона довела, живість і пульс є. А рядків немає ні від кого, разом із
    # пожежами, і DeadSet скаже про це лише за вікном повторів — тож дзвонить перша ж спроба.
    it "в обидва боки будить чергового одразу й лишає в лозі рядок, до якого веде порада" do
      rule = alert_rule("sn-alert-wire-era-mismatch")
      advised = rule.dig("annotations", "description")[/рядок «([^»]+)»/, 1]
      allow(Rails.logger).to receive(:error)

      { "false" => ccm_batch, "true" => ecb_batch }.each do |flag, batch|
        ENV["TELEMETRY_CCM_ENABLED"] = flag # cleanup: глобальний ENV-snapshot у rails_helper
        expect { expect { perform_as(SecureRandom.hex(12), batch) }.to raise_error(described_class::WireEraMismatchError) }
          .to change { seen_by("sn-alert-wire-era-mismatch") }.by(1)
      end
      expect(rule.dig("labels", "severity")).to eq("critical")
      expect(Rails.logger).to have_received(:error).with(a_string_including(gateway.uid, advised)).twice
    end
  end

  # 🔴 [ARCH.109 · S2.4] Порт інтейку відкритий світові, а UID їде відкритим текстом: 48 випадкових байтів під ним
  # розшифровуються в шум. Черговий прокидається лише від того, що сказала сама Королева, — від підписаного батча.
  describe "хто може розбудити чергового" do
    before { allow(TelemetryUnpackerService).to receive(:call).and_call_original }

    def deliver(payload)
      described_class.new.perform(Base64.strict_encode64(payload), "203.0.113.7", gateway.uid)
    end

    def signed(iv_ct, health: nil) = build_signed_payload(seed_hex: keypair[:seed_hex], uid: gateway.uid, iv_ct:, health:)

    it "випадкові байти під відомим UID — warning, а не P0, і рядка в стрічці організації немає" do
      expect { deliver(OpenSSL::Random.random_bytes(48)) }
        .to spare("sn-alert-fraud-detected").and fire("sn-alert-unattested-rejects")
      expect(Turbo::StreamsChannel).not_to have_received(:broadcast_prepend_to)
    end

    it "той самий невідомий DID у підписаному батчі — P0, і стрічка його показує" do
      stranger = build_chunk("FFFFFFFF", -70, 3500, 25, 0, 100, 10, 3)

      expect { deliver(signed(encrypt_body(stranger, key_record.binary_key))) }
        .to fire("sn-alert-fraud-detected").and spare("sn-alert-unattested-rejects")
      expect(Turbo::StreamsChannel).to have_received(:broadcast_prepend_to)
    end

    # Порада правила шле до логу, тож судимо обидва кінці разом: фраза — з yaml, рядок — від справжнього батча. Правило
    # запалює й той, з якого дещо лягло, і навіть той, що ліг цілком (бали поза смугою прошивки).
    it "порада про непідписане веде до рядка з UID Королеви, хоч скільки кадрів лягло" do
      advised = alert_rule("sn-alert-unattested-rejects").dig("annotations", "description")[/· Королева <UID>/]
      create(:hardware_key, device_uid: create(:tree, did: "SNET-0000ABCD", cluster: cluster).did, aes_key_hex: SecureRandom.hex(16).upcase)
      own, stranger = %w[0000ABCD FFFFFFFF].map { |did| build_chunk(did, -70, 3500, 25, 0, 100, 10, 3) }
      off_band = build_chunk("0000ABCD", -70, 3500, 25, 0, 100, 2, 3)
      allow(Rails.logger).to receive(:warn)

      [ stranger, own + stranger, off_band ].each do |batch|
        expect { deliver(encrypt_body(batch, key_record.binary_key)) }.to change { seen_by("sn-alert-unattested-rejects") }.by(1)
      end
      expect(TelemetryLog.count).to eq(2)
      expect(Rails.logger).to have_received(:warn).with(a_string_including(advised.sub("<UID>", gateway.uid))).exactly(3).times
    end

    # CCM: досить одного перехопленого батча. Біт IV перевертає байт gossip першого запису — він в AAD, і MIC не сходиться.
    it "перехоплений батч без підпису й зі зміненим бітом — не P0; розбитий MIC у підписаному — P0" do
      ENV["TELEMETRY_CCM_ENABLED"] = "true" # cleanup: глобальний ENV-snapshot у rails_helper
      tree_key = create(:hardware_key, device_uid: create(:tree, did: "SNET-0000ABCD").did, aes_key_hex: SecureRandom.hex(16).upcase)
      frame = build_ccm_chunk(did_hex: "0000ABCD", key: tree_key.binary_key, rssi: -70, vcap: 3300, temp: 20,
                              dt: 100, status: 0, ttl: 3, fc: 7)
      tampered = encrypt_body(frame, key_record.binary_key)
      tampered.setbyte(5, tampered.getbyte(5) ^ 0x01)

      expect { deliver(tampered) }.to spare("sn-alert-ccm-mic-fail").and fire("sn-alert-unattested-rejects")
      expect { deliver(signed(tampered, health: ccm_health)) }.to fire("sn-alert-ccm-mic-fail")
    end

    # ECB: байт статусу першого запису — останній у першому блоці, тож біт IV перевертає рівно його, і звичайний кадр стає
    # «панікою» з лічильником у байтах 14..15. Далі досить повторювати той самий батч. Тут ці байти ненульові навмисно:
    # Солдат пише в них 0, а паніку з нулем сторож повтору пропускає.
    it "повтор перехопленого батча, перетвореного на паніку, — не P0; той самий повтор у підписаному — P0" do
      create(:hardware_key, device_uid: create(:tree, did: "SNET-0000ABCD", cluster: cluster).did, aes_key_hex: SecureRandom.hex(16).upcase)
      forged = encrypt_body(build_chunk("0000ABCD", -70, 3500, 25, 0, 100, 10, 3, "\x00\x00\x5A\x00".b), key_record.binary_key)
      forged.setbyte(15, forged.getbyte(15) ^ TelemetryUnpackerService::PANIC_FLAG_BIT)
      expect { deliver(forged) }.to change { TelemetryLog.where(panic: true).count }.by(1)
      allow(Rails.logger).to receive(:warn)

      expect { deliver(forged) }.to spare("sn-alert-panic-replay").and fire("sn-alert-unattested-rejects")
      expect(Rails.logger).to have_received(:warn).with(a_string_including("SNET-0000ABCD", "· Королева #{gateway.uid}"))
      expect { deliver(signed(forged)) }.to fire("sn-alert-panic-replay").and spare("sn-alert-unattested-rejects")
    end
  end

  describe "#perform з legacy-батчем (L0, незмінна поведінка)" do
    it "проходить як gateway_attested: false" do
      legacy = encrypt_body("LEGACY_BATCH", key_record.binary_key)
      described_class.new.perform(Base64.strict_encode64(legacy), "10.0.0.1", gateway.uid)

      expect(TelemetryUnpackerService).to have_received(:call)
        .with(anything, gateway.id, gateway_attested: false, qatt_envelope_sha256: nil, received_at: nil)
    end
  end
end
