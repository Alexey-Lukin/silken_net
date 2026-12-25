# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"
require "coap_client"

# [SEC.20 Rails-half + FW.60] Шов-тест deploy-тракту poll-ерою: HTTP deploy →
# Ota::DeploymentDispatcherService (pending_firmware_id-таргет) → Queen-poll
# крізь РЕАЛЬНИЙ CoapGate/CoapServerPdu → OTA-hint → stateless chunk-server →
# спостережене підтвердження доставки (fw= у наступному poll'і).
#
# Клас бага, який цей файл вбиває назавжди: «два зелені кінці, мертвий шов» —
# тут немає жодного мока derivation-ланцюга: PDU парситься реальним парсером,
# конверт шифрується реальним CoapEncryption, чанки — реальним
# OtaPackagerService (включно з FW.23 трейлером печатки). Мокнуто лише Turbo.
RSpec.describe "OTA deploy tract (FW.60 poll-ера)", type: :request do
  let(:organization) { create(:organization) }
  let(:admin) { create(:user, :admin, organization: organization) }
  let(:headers) { { "Authorization" => "Bearer #{admin.generate_token_for(:api_access)}" } }
  let(:cluster) { create(:cluster, organization: organization) }
  let!(:gateway) { create(:gateway, cluster: cluster, state: :idle) }
  # ⚖️ [FW.66 S4] Диспетчер читає еру Королеви з її останнього пульсу; без нього — відмова.
  let!(:era_pulse) { create(:gateway_telemetry_log, gateway: gateway) }
  let!(:key_record) { create(:hardware_key, device_uid: gateway.uid) }
  let!(:firmware) { create(:bio_contract_firmware, bytecode_payload: "AB" * 64) }
  # [FW.60] Тег відповіді чинний лише для свого запиту — запамʼятовуємо `m=` останнього.
  let(:sent_macs) { {} }

  before do
    allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)
    CoapGate::REPLY_CACHE.clear
    Rails.cache.clear
  end


  # Незалежний GET-білдер (не реюзить CoapServerPdu/CoapClient — спека мусить
  # ловити регресію нашого ж парсера чужими байтами, дзеркало coap_smoke).
  # [SEC.38] Як і Королева, підписує запит останньою опцією `m=` (sign: false — чужий відправник).
  def coap_get(segments, query: nil, mid: 0x2211, sign: true)
    pdu = [ 0x40, 0x01, mid ].pack("CCn") # ver=1 CON, code 0.01 GET, TKL=0
    option_number = 0
    emit = lambda do |number, value|
      delta = number - option_number
      option_number = number
      d_nib, d_ext = delta > 12 ? [ 13, [ delta - 13 ].pack("C") ] : [ delta, "" ]
      l_nib, l_ext = value.bytesize > 12 ? [ 13, [ value.bytesize - 13 ].pack("C") ] : [ value.bytesize, "" ]
      pdu << [ (d_nib << 4) | l_nib ].pack("C") << d_ext << l_ext << value
    end
    segments.each { |seg| emit.call(11, seg) }                    # Uri-Path
    pairs = Array(query)
    if sign
      mac = Downlink::PullMac.hex(keyc: key_record.coap_binary_key, route: segments[0], uid: segments[1],
                                  mid: mid, raw_query: pairs)
      pairs += [ "m=#{mac}" ]
      sent_macs[:last] = mac
    end
    pairs.each { |pair| emit.call(15, pair) }                     # Uri-Query: RFC — опція на пару
    pdu
  end

  # Розпаковка poll-відповіді: 2.05 → [IV:16][CBC][тег:16] → тег звірено → strip [0x9C][ts:4] → inner.
  def unwrap(reply)
    expect(reply.getbyte(1)).to eq(0x45) # 2.05 Content
    marker = reply.index("\xFF".b)
    sealed = reply.byteslice(marker + 1, reply.bytesize)
    envelope = sealed.byteslice(0, sealed.bytesize - Downlink::PullMac::REPLY_TAG_LEN)
    # [FW.60] Тег чинний лише для СВОГО запиту — як його звіряє Королева.
    expect(sealed.byteslice(-Downlink::PullMac::REPLY_TAG_LEN, Downlink::PullMac::REPLY_TAG_LEN))
      .to eq(Downlink::PullMac.reply_tag(keyc: key_record.coap_binary_key, m_hex: sent_macs[:last], envelope: envelope))
    cipher = OpenSSL::Cipher.new("aes-256-cbc").decrypt
    cipher.key = key_record.binary_key
    cipher.iv = envelope.byteslice(0, 16)
    cipher.padding = 0
    plain = cipher.update(envelope.byteslice(16, envelope.bytesize)) + cipher.final
    expect(plain.getbyte(0)).to eq(0x9C) # time-sync конверт у КОЖНІЙ відповіді
    plain.byteslice(5, plain.bytesize)   # inner (+ zero-pad хвіст)
  end

  def poll(fw:, mid:)
    CoapGate.handle_datagram(
      data: coap_get([ "poll", gateway.uid ], query: "fw=#{fw}", mid: mid),
      gateway_ip: "10.0.0.9"
    )
  end

  def deploy!
    post "/firmwares/#{firmware.id}/deploy",
         params: { cluster_id: cluster.id }, headers: headers, as: :json
  end

  def packages
    @packages ||= OtaPackagerService.prepare(
      firmware, chunk_size: OtaChunkable::CHUNK_SIZE, cluster_id: cluster.id
    )[:packages].to_a
  end

  def fetch_chunk(ch, mid: 0x2000 + ch)
    CoapGate.handle_datagram(
      data: coap_get([ "ota", gateway.uid ], query: [ "v=#{firmware.id}", "ch=#{ch}" ], mid: mid),
      gateway_ip: "10.0.0.9"
    )
  end

  it "deploy targets the gateway; first poll (fw=0, ребут) answers an OTA-hint and arms ARCH.59" do
    deploy!

    expect(response).to have_http_status(:accepted)
    expect(gateway.reload.pending_firmware_id).to eq(firmware.id)
    expect(cluster.reload.ota_version_hiwater).to eq(firmware.id)

    inner = unwrap(poll(fw: 0, mid: 0x1001))
    expect(inner.getbyte(0)).to eq(0x9F)
    expect(inner.byteslice(1, 6).unpack("Nn")).to eq([ firmware.id, packages.size ])
    expect(gateway.reload.state).to eq("updating")
    expect(gateway.ota_started_at).to be_present
  end

  it "chunk-server serves every package byte-identical to the real packager, 4.04 out of range" do
    deploy!
    poll(fw: 0, mid: 0x1001) # hint → updating

    # Prosopite-пауза: N однакових lookup'ів = N окремих датаграм-обробок
    # в одному спек-прикладі, не реальний N+1.
    begin
      Prosopite.pause if defined?(Prosopite)
      packages.each_with_index do |package, ch|
        fetched = unwrap(fetch_chunk(ch))
        expect(fetched.byteslice(0, package.bytesize)).to eq(package)
      end
      # ch поза межами → 4.04 (Queen перечитає hint, не отримає сміття)
      expect(fetch_chunk(packages.size, mid: 0x2FFF).getbyte(1)).to eq(0x84)
    ensure
      Prosopite.resume if defined?(Prosopite)
    end
  end

  it "observed confirmation: poll with fw=<id> retires the campaign and answers time-only" do
    deploy!
    poll(fw: 0, mid: 0x1001)

    inner = unwrap(poll(fw: firmware.id, mid: 0x1002))

    expect(inner.bytes).to all(eq(0)) # порожній inner = лише time-sync
    gateway.reload
    expect(gateway.pending_firmware_id).to be_nil
    expect(gateway.state).to eq("idle")
    expect(gateway.firmware_version).to eq(firmware.version)
  end

  # [SEC.38] Той самий `fw=`, що вище закриває кампанію, — від відправника без MAC.
  # Доти він закривав її так само: Rails вірив query будь-кого, хто знав uid.
  it "a poll without a valid MAC cannot retire the campaign" do
    deploy!
    poll(fw: 0, mid: 0x1001)

    forged = CoapGate.handle_datagram(
      data: coap_get([ "poll", gateway.uid ], query: "fw=#{firmware.id}", mid: 0x1002, sign: false),
      gateway_ip: "10.6.6.6"
    )

    expect(forged.getbyte(1)).to eq(0x81) # 4.01 Unauthorized
    expect(gateway.reload.pending_firmware_id).to eq(firmware.id)
    expect(gateway.firmware_version).not_to eq(firmware.version)
  end

  # ⚖️ [SEC.20 — врізка 04_03 §5.7] Виправлена версія застала Королеву посеред старішої. На дроті це 4.04 на чанк старої —
  # докачка гасне (`Coap_Reply_Client_Error`), — а далі hint із новим `fw`, з якого прошивка починає з чистого буфера
  # (`Ota_Hint_Starts_Campaign`). Луна старої, яку вона таки зібрала, нової не закриває.
  it "a newer version takes over a Queen halfway through an older one" do
    newer = create(:bio_contract_firmware, bytecode_payload: "CD" * 64)
    deploy!
    poll(fw: 0, mid: 0x1001)
    expect(fetch_chunk(0).getbyte(1)).to eq(0x45)

    post "/firmwares/#{newer.id}/deploy", params: { cluster_id: cluster.id }, headers: headers, as: :json
    expect(response.parsed_body).to include("dispatched_gateways" => 1, "retargeted_gateways" => [ gateway.uid ])

    expect(fetch_chunk(1).getbyte(1)).to eq(0x84)
    expect(unwrap(poll(fw: firmware.id, mid: 0x1002)).unpack("CN")).to eq([ 0x9F, newer.id ])
    expect(gateway.reload).to have_attributes(pending_firmware_id: newer.id, state: "updating")
    # Кожна кампанія починає бар зі своїх 0 %: інакше на відкритій сторінці висів би лічильник чанків старої.
    expect(Turbo::StreamsChannel).to have_received(:broadcast_replace_to)
      .with(anything, hash_including(html: include("width: 0%"))).twice

    poll(fw: newer.id, mid: 0x1003)
    expect(gateway.reload).to have_attributes(pending_firmware_id: nil, state: "idle", firmware_version: newer.version)
  end

  # 🔴 [FW.68 · SEC.38] MAC свіжості не несе: перехоплений справжній poll можна слати знову байт у байт, скільки завгодно.
  # Доставлена кампанія від цього не сміє відкриватись — інакше Королева тягла б її знову й знову.
  it "a replayed genuine fw=0 datagram does not reopen a delivered campaign" do
    deploy!
    captured = coap_get([ "poll", gateway.uid ], query: "fw=0", mid: 0x1001)
    CoapGate.handle_datagram(data: captured, gateway_ip: "10.0.0.9")
    poll(fw: firmware.id, mid: 0x1002)
    campaign = %w[pending_firmware_id firmware_version ota_started_at state]

    expect { CoapGate.handle_datagram(data: captured, gateway_ip: "10.6.6.6") }
      .not_to(change { gateway.reload.attributes.slice(*campaign) }
        .from("pending_firmware_id" => nil, "firmware_version" => firmware.version, "ota_started_at" => nil, "state" => "idle"))
  end

  # [FW.68] Дзеркало прикладу вище: той самий `fw=0`, але перед ним — підписаний heartbeat нового життя, крізь ту саму
  # Браму. Часу на першому флаші після ребуту Королева ще не знає, тож `ts` у ньому 0.
  it "a signed heartbeat of a new boot brings the delivered campaign back" do
    seed = SecureRandom.hex(32)
    key_record.update!(ed25519_public_key_hex: Ed25519Crypto::SigningService.public_key_from_seed(seed))
    deploy!
    poll(fw: firmware.id, mid: 0x1002)

    health = [ 0, 0, 0, 0, 0, 0, 22, 0 ].pack("C8") # аптайм 0 хв
    body = [ 0x02, 0, 1 ].pack("CNN") + health + OpenSSL::Random.random_bytes(16)
    signed = UnpackTelemetryWorker::QATT_DOMAIN_TAG + [ gateway.uid.bytesize ].pack("C") + gateway.uid.b + body
    heartbeat = body + [ Ed25519Crypto::SigningService.sign(seed, signed) ].pack("H*")
    CoapGate.handle_datagram(gateway_ip: "10.0.0.9", data: CoapClient.build_put(
      message_id: 0x2001, path: "/telemetry/batch/#{gateway.uid}", payload: heartbeat
    ))
    [ UnpackTelemetryWorker, GatewayTelemetryWorker ].each(&:drain)

    expect(unwrap(poll(fw: 0, mid: 0x2002)).unpack("CN")).to eq([ 0x9F, firmware.id ])
  end

  it "answers a duplicated datagram (same MID and same request) with byte-identical reply without re-derivation" do
    post "/firmwares/#{firmware.id}/deploy",
         params: { cluster_id: cluster.id }, headers: headers, as: :json

    first  = poll(fw: 0, mid: 0x3333)
    replay = poll(fw: 0, mid: 0x3333)

    expect(replay).to eq(first)
  end

  it "replaying the same campaign after completion is rejected by the hiwater guard" do
    post "/firmwares/#{firmware.id}/deploy",
         params: { cluster_id: cluster.id }, headers: headers, as: :json
    poll(fw: 0, mid: 0x4001)               # hint → updating
    poll(fw: firmware.id, mid: 0x4002)     # зібрано → confirmed

    post "/firmwares/#{firmware.id}/deploy",
         params: { cluster_id: cluster.id }, headers: headers, as: :json

    expect(response).to have_http_status(:unprocessable_content)
    expect(gateway.reload.pending_firmware_id).to be_nil
  end
end
