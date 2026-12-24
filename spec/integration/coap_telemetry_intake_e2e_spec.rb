# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"
require "coap_client"

# [FW.56 e2e] Queen-PDU ↔ Rails CoAP-intake: доводимо граматику end-to-end
# софтом. PDU будується wire-дзеркалом firmware Coap_Build_Put
# (golden-parity: spec/lib/coap_server_pdu_spec.rb ↔ test_at_engine.c),
# проходить вердикт Брами (CoapServerPdu = pure-ядро lib/daemons/coap_listener)
# і РЕАЛЬНИЙ конвеєр UnpackTelemetryWorker → AES-256-CBC decrypt →
# TelemetryUnpackerService. MID = 0x00FF навмисно: пін-кейс бага старого
# парсера (data.index маркера ловив 0xFF у заголовку).
# [ARCH.54] DID=0-sentinel МЕРТВИЙ (health їде QATT-v2 конвертом) — кейси
# нижче пінять ОБИДВІ нові поведінки: drop псевдодерева + пульс з header'а.
RSpec.describe "CoAP intake e2e: Queen PDU grammar → Rails pipeline", type: :integration do
  let(:cluster)    { create(:cluster) }
  let(:gateway)    { create(:gateway, cluster: cluster, ip_address: "10.7.0.7") }
  let(:key_record) { create(:hardware_key, device_uid: gateway.uid) }

  # Queen-Sentinel батч (DID=0, RSSI=0 — локальний; 03_02 §7): канонічний
  # wire-білдер TelemetryChunkHelper (auto-include за *telemetry*-шляхом).
  let(:sentinel_chunk) { build_chunk("00000000", 0, 4_100, 25, 22, 3_600, 7, 0) }

  # AES-256-CBC конверт Королеви: [IV:16][ct], zero-padding до блоку —
  # точний flush-формат firmware (03_02 §3).
  let(:encrypted_batch) do
    cipher = OpenSSL::Cipher.new("aes-256-cbc")
    cipher.encrypt
    cipher.key = key_record.binary_key
    iv = cipher.random_iv
    cipher.padding = 0

    pad = (16 - (sentinel_chunk.bytesize % 16)) % 16
    iv + cipher.update(sentinel_chunk + ("\x00".b * pad)) + cipher.final
  end

  before do
    key_record
    allow(Turbo::StreamsChannel).to receive(:broadcast_prepend_to)
    allow(Turbo::StreamsChannel).to receive(:broadcast_remove_to)
    allow(ActionCable.server).to receive(:broadcast)
  end

  it "проводить батч крізь Браму; DID=0-псевдодерево ДРОПАЄТЬСЯ (ARCH.54)" do
    pdu = CoapClient.build_put(
      message_id: 0x00FF,
      path: "/telemetry/batch/#{gateway.uid}",
      payload: encrypted_batch
    )

    # 1. Брама: парсинг + маршрутизація (те, що демон робить між recvfrom
    #    і perform_async) — payload мусить пережити wire байт-у-байт.
    result = CoapServerPdu.handle_telemetry_datagram(pdu)

    expect(result.status).to eq(:telemetry_batch)
    expect(result.gateway_uid).to eq(gateway.uid)
    expect(result.payload).to eq(encrypted_batch)

    # 2. ACK 2.04 з нашим MID — рівно ті байти, що firmware
    #    Coap_Reply_Confirms зараховує як доставку (test_at_engine.c:
    #    "604400FF") і лише після яких Королева чистить CIFO (FW.51).
    expect(result.reply.unpack1("H*").upcase).to eq("604400FF")

    # 3. Реальний конвеєр: decrypt → unpack → DID=0 drop (пін ARCH.54:
    #    health більше не маскується під дерево; TelemetryLog теж не росте).
    worker_args = [ Base64.strict_encode64(result.payload),
                    "10.7.0.7", result.gateway_uid ]
    expect do
      expect do
        UnpackTelemetryWorker.new.perform(*worker_args)
      end.not_to change { GatewayTelemetryWorker.jobs.size }
    end.not_to change(TelemetryLog, :count)
  end

  it "[ARCH.54] проводить v2-heartbeat крізь Браму до пульсу GatewayTelemetryWorker" do
    seed_hex = SecureRandom.hex(32)
    key_record.update!(
      ed25519_public_key_hex: Ed25519Crypto::SigningService.public_key_from_seed(seed_hex)
    )

    health = [ 0, 20, 190, 12, 0, 0, 22, 0 ].pack("C8") # uptime 5310, cifo 12, csq 22
    body = [ 0x02, Time.current.to_i, 1 ].pack("CNN") + health +
           OpenSSL::Random.random_bytes(16) # IV; ct = 0 (empty-flush)
    message = UnpackTelemetryWorker::QATT_DOMAIN_TAG +
              [ gateway.uid.bytesize ].pack("C") + gateway.uid.b + body
    heartbeat = body + [ Ed25519Crypto::SigningService.sign(seed_hex, message) ].pack("H*")

    pdu = CoapClient.build_put(
      message_id: 0x0042,
      path: "/telemetry/batch/#{gateway.uid}",
      payload: heartbeat
    )
    result = CoapServerPdu.handle_telemetry_datagram(pdu)
    expect(result.status).to eq(:telemetry_batch)

    received_iso = 3.minutes.ago.utc.iso8601
    expect do
      UnpackTelemetryWorker.new.perform(
        Base64.strict_encode64(result.payload), "10.7.0.7", result.gateway_uid, received_iso
      )
    end.to change { GatewayTelemetryWorker.jobs.size }.by(1)

    job_args = GatewayTelemetryWorker.jobs.last["args"]
    # [ARCH.59 лік 2] Пульс несе той самий момент прийому, що й конверт.
    expect(job_args[2]).to eq(received_iso)
    expect(job_args[0]).to eq(gateway.uid)
    expect(job_args[1]).to include(
      "uptime_min" => 5310, "cifo_fill" => 12, "cellular_signal_csq" => 22
    )
    expect(gateway.reload.last_attested_at).to be_present
  end

  # 🔴 [ARCH.75 · ARCH.109] Живість рухає лише доказ, тож Королева, чий ключ підпису розійшовся з реєстром або в нього не
  # потрапив, за вікно стає `faulty`, хоч щогодини приходить по накази з чинним HMAC. Присуд «наказ мертвий, коли
  # Королева faulty» був про тишу, а не про неї: доти свіп гасив їй чергу, і протокол не замовляв сирени.
  describe "Королева без чинного підпису, що далі поллить" do
    let(:signing_seed) { SecureRandom.hex(32) }
    let!(:siren) { create(:actuator, :fire_siren, gateway: gateway) }
    let!(:queued) { create(:actuator_command, actuator: create(:actuator, :water_valve, gateway: gateway), command_payload: "OPEN_VALVE") }

    before do
      allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)
      CoapGate::REPLY_CACHE.clear
    end

    def rejected_heartbeat!
      body = [ 0x02, Time.current.to_i, 1 ].pack("CNN") + [ 0, 20, 190, 12, 0, 0, 22, 0 ].pack("C8") + OpenSSL::Random.random_bytes(16)
      message = UnpackTelemetryWorker::QATT_DOMAIN_TAG + [ gateway.uid.bytesize ].pack("C") + gateway.uid.b + body
      envelope = body + [ Ed25519Crypto::SigningService.sign(signing_seed, message) ].pack("H*")
      UnpackTelemetryWorker.new.perform(Base64.strict_encode64(envelope), "10.7.0.7", gateway.uid, Time.current.utc.iso8601)
    end

    # Справжня датаграма GET poll/<uid>?fw=0&m=… — крізь ту саму Браму, що й у демона.
    def poll!(mid)
      mac = Downlink::PullMac.hex(keyc: key_record.coap_binary_key, route: "poll", uid: gateway.uid, mid: mid, raw_query: [ "fw=0" ])
      options = CoapClient.encode_option(11, "poll") + CoapClient.encode_option(0, gateway.uid) +
                CoapClient.encode_option(4, "fw=0") + CoapClient.encode_option(0, "m=#{mac}")
      CoapGate.handle_datagram(data: [ 0x40, 0x01, mid ].pack("CCn") + options, gateway_ip: "10.7.0.7")
    end

    { "ключ розійшовся з реєстром" => -> { Ed25519Crypto::SigningService.generate_keypair[:public_key_hex] },
      "ключ прошито, але не зареєстровано" => -> { nil } }.each do |why, registered|
      it "#{why}: шлюз faulty, але черга ціла і сирена доїжджає наступним poll-ом" do
        key_record.update!(ed25519_public_key_hex: registered.call)
        gateway.update_column(:last_seen_at, 3.hours.ago)

        rejected_heartbeat!
        poll!(0x0101)
        GatewayStalenessSweepWorker.new.perform
        EmergencyResponseService.call(create(:ews_alert, :fire, cluster: cluster))
        poll!(0x0102)

        expect(gateway.reload).to be_faulty # poll живості не доводить — сторож тиші горить, як і має
        expect(EwsAlert.unresolved.alert_type_queen_offline.count).to eq(1)
        expect(queued.reload).not_to be_status_failed
        expect(siren.commands.sole).to have_attributes(command_payload: "ACTIVATE_SIREN", status: "sent")
      end
    end
  end

  it "не пускає в конвеєр сміття: RST замість ACK → Королева тримає кеш" do
    truncated = CoapClient.build_put(
      message_id: 0x00FF,
      path: "/telemetry/batch/#{gateway.uid}",
      payload: encrypted_batch
    ).byteslice(0, 6) # обірваний посеред опційного заголовка

    result = CoapServerPdu.handle_telemetry_datagram(truncated)

    expect(result.status).to eq(:malformed)
    expect(result.reply.getbyte(0) >> 4 & 0x03).to eq(CoapServerPdu::TYPE_RST)
  end
end
