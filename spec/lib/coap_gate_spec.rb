# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"
require "coap_client"
require "sentry/test_helper"

# [FW.56] Money-path front-door: CoapGate.handle_datagram МУСИТЬ поставити батч
# у чергу ПЕРЕД поверненням reply (яким демон шле ACK 2.04). Інакше Королева
# почистить CIFO [FW.51] на батч, який Redis не прийняв → тиха втрата телеметрії.
# Раніше інваріант тримався лише порядком рядків демона (редаговано PERF.1 без guard).
RSpec.describe CoapGate do
  let(:gateway_ip) { "10.0.0.7" }
  let(:reply_bytes) { "\x60\x44".b }

  before do
    allow($stdout).to receive(:puts)
    allow(SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL).to receive(:increment)
  end

  def result(status:, payload: nil, reply: nil, gateway_uid: nil)
    instance_double(CoapServerPdu::Intake, status: status, payload: payload, reply: reply, gateway_uid: gateway_uid)
  end

  context "when telemetry_batch — enqueue ПЕРЕД ACK" do
    before do
      allow(CoapServerPdu).to receive(:handle_telemetry_datagram)
        .and_return(result(status: :telemetry_batch, payload: "batch",
                           reply: reply_bytes, gateway_uid: "SNET-Q-AABBCCDD"))
    end

    it "ставить у чергу і повертає reply для ACK" do
      allow(UnpackTelemetryWorker).to receive(:perform_async)

      expect(described_class.handle_datagram(data: "small", gateway_ip: gateway_ip)).to eq(reply_bytes)
      expect(UnpackTelemetryWorker).to have_received(:perform_async)
    end

    it "НЕ повертає reply, якщо enqueue впав (демон не шле ACK) + метрика enqueue_error" do
      allow(UnpackTelemetryWorker).to receive(:perform_async).and_raise(StandardError, "redis down")

      expect { described_class.handle_datagram(data: "small", gateway_ip: gateway_ip) }
        .to raise_error(StandardError, "redis down")

      expect(SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL)
        .to have_received(:increment).with(labels: { status: "enqueue_error" })
    end
  end

  it "oversized → nil (мовчазний дроп, без парсингу/черги, FW.51)" do
    allow(CoapServerPdu).to receive(:handle_telemetry_datagram)
    allow(UnpackTelemetryWorker).to receive(:perform_async)

    expect(described_class.handle_datagram(data: "x" * described_class::MAX_PACKET_SIZE, gateway_ip: gateway_ip)).to be_nil
    expect(CoapServerPdu).not_to have_received(:handle_telemetry_datagram)
    expect(UnpackTelemetryWorker).not_to have_received(:perform_async)
  end

  it "unknown_route → reply без черги" do
    allow(CoapServerPdu).to receive(:handle_telemetry_datagram)
      .and_return(result(status: :unknown_route, reply: reply_bytes))
    allow(UnpackTelemetryWorker).to receive(:perform_async)

    expect(described_class.handle_datagram(data: "small", gateway_ip: gateway_ip)).to eq(reply_bytes)
    expect(UnpackTelemetryWorker).not_to have_received(:perform_async)
  end

  it "malformed → reply без черги" do
    allow(CoapServerPdu).to receive(:handle_telemetry_datagram)
      .and_return(result(status: :malformed, reply: reply_bytes))
    allow(UnpackTelemetryWorker).to receive(:perform_async)

    expect(described_class.handle_datagram(data: "small", gateway_ip: gateway_ip)).to eq(reply_bytes)
    expect(UnpackTelemetryWorker).not_to have_received(:perform_async)
  end

  # 🔴 UID їде з дроту, а далі — у рядок логу, у JSON черги й у запит до бази. Рядок «Poll SNET-Q-…» цитує P0
  # `sn-alert-gateway-faulty`: за ним черговий вирішує, їхати чи ні, тож новий рядок усередині UID не сміє його підробити,
  # а не-ASCII — звести датаграму до винятку, тобто до події в Sentry.
  it "answers 4.04 to a UID the firmware never writes — it reaches neither the log, nor the queue, nor the database" do
    lines = []
    allow($stdout).to receive(:puts) { |line| lines << line }
    allow(UnpackTelemetryWorker).to receive(:perform_async)
    allow(DeviceEventWorker).to receive(:perform_async)
    allow(Gateway).to receive(:find_by).and_call_original

    [ "x\n[12:00:01] Poll SNET-Q-AABBCCDD: 96", "SNET-Q-\xFF\xFE", "СНЕТ-Q-1", "S" * 32 ].map(&:b).each do |uid|
      poll = [ 0x40, 0x01, 7 ].pack("CCn") + CoapClient.encode_option(11, "poll") + CoapClient.encode_option(0, uid)
      datagrams = [ "telemetry/batch", "device/event" ].map { |route|
        CoapClient.build_put(message_id: 7, path: "/#{route}/".b + uid, payload: "\x01".b)
      }

      replies = [ *datagrams, poll ].map { |data| described_class.handle_datagram(data: data, gateway_ip: gateway_ip) }
      expect(replies).to all(eq([ "60840007" ].pack("H*")))
    end

    expect(lines).to all(satisfy { |line| line.exclude?("\n") && line.exclude?("Poll") })
    expect(UnpackTelemetryWorker).not_to have_received(:perform_async)
    expect(DeviceEventWorker).not_to have_received(:perform_async)
    expect(Gateway).not_to have_received(:find_by)
  end

  # [INF.17 · FW.60] Анкер-демона ніхто не скрейпить, тож про відмову poll'а каже лише Sentry. Подію ловить тестовий
  # ТРАНСПОРТ, а не стаб виклику: стаб був би зелений і на формі, яку Sentry відкидає ще до відправки.
  describe ".report_failure" do
    include Sentry::TestHelper

    before do
      described_class::FAILURE_REPORTED_AT.clear
      setup_sentry_test
    end

    after { teardown_sentry_test }

    # `teardown_sentry_test` знімає лише верхній шар: у базовому лишається клієнт із тестовим конфігом
    # (`background_worker_threads = 0`), і `sentry_spec`, що біжить після, судив би вже його.
    around do |example|
      client = Sentry.get_current_client
      example.run
      Sentry.get_main_hub.bind_client(client)
    end

    # Генерований, а не літерал: подія несе рядки коду навколо кадрів стека, і літерал знайшовся б у самій спеці.
    let(:password) { SecureRandom.hex(8) }

    # Відмова пароля бази після ротації: `PG::ConnectionBad` стоїть в `excluded_exceptions`, і Sentry дивиться
    # на весь ланцюг причин.
    def refused_database
      raise PG::ConnectionBad, "password authentication failed for user silken"
    rescue PG::ConnectionBad
      begin
        raise ActiveRecord::DatabaseConnectionError, "postgres://silken:#{password}@10.0.0.3/silken_net"
      rescue ActiveRecord::DatabaseConnectionError => e
        e
      end
    end

    it "reaches Sentry with the error class even when the cause is on the exclusion list — and without its text" do
      described_class.report_failure(refused_database)

      expect(sentry_events.map(&:message)).to eq([ "coap: ActiveRecord::DatabaseConnectionError" ])
      expect(sentry_events.sole.to_h.to_s).not_to include(password)
    end

    it "reports a class once per window, not once per datagram of every Queen" do
      3.times { described_class.report_failure(refused_database) }
      expect(sentry_events.size).to eq(1)

      described_class.report_failure(ArgumentError.new("інша відмова"))
      travel_to((described_class::FAILURE_REPORT_INTERVAL + 1.second).from_now) { described_class.report_failure(refused_database) }
      expect(sentry_events.size).to eq(3)
    end

    # Сам цикл демона жодна спека не виконує, тож дріт — пін на тексті: без виклику тут метод вище мертвий.
    it "is what the daemon's rescue calls" do
      daemon = Rails.root.join("lib/daemons/coap_listener").read

      expect(daemon[/rescue StandardError => e\n(.*?)\n  end/m, 1]).to include("CoapGate.report_failure(e)")
    end
  end

  # [FW.60] Queen-pull гілки: poll + ota chunk-server
  describe "downlink poll (FW.60)" do
    let(:request) do
      instance_double(CoapServerPdu::Request, type: CoapServerPdu::TYPE_CON, message_id: 7)
    end

    def poll_result(uid: "SNET-Q-00000001", req: request, query: {})
      result(status: :downlink_poll, gateway_uid: uid).tap do |r|
        allow(r).to receive_messages(request: req, query: query)
      end
    end

    before do
      CoapGate::REPLY_CACHE.clear
      # [SEC.38] Автентичність тут стабимо: MAC судять pull_mac_spec (golden-вектори) і
      # ota_deploy_tract_spec (справжні датаграми); ця спека — про маршрутизацію гейту.
      allow(Downlink::PullMac).to receive(:authentic?).and_return(true)
      # Тег відповіді — те саме: справжню криптографію судять pull_mac_spec і ota_deploy_tract_spec.
      allow(Downlink::PullMac).to receive(:seal_reply) { |envelope:, **| envelope }
    end

    it "derive'ить чергу і відповідає 2.05 з конвертом" do
      gateway = create(:gateway)
      allow(Downlink::PendingQueueService).to receive(:poll_reply)
        .with(gateway: gateway, query: {}).and_return("ENVELOPE".b)
      allow(CoapServerPdu).to receive_messages(handle_telemetry_datagram: poll_result(uid: gateway.uid), build_content: "REPLY205".b)

      expect(described_class.handle_datagram(data: "x", gateway_ip: gateway_ip)).to eq("REPLY205".b)
      expect(Downlink::PullMac).to have_received(:seal_reply)
        .with(gateway: gateway, result: anything, envelope: "ENVELOPE".b)
    end

    it "невідомий uid → 4.04, derivation не торкається" do
      allow(CoapServerPdu).to receive_messages(handle_telemetry_datagram: poll_result(uid: "SNET-Q-DEADBEEF"), build_ack: "ACK404".b)
      allow(Downlink::PendingQueueService).to receive(:poll_reply)

      expect(described_class.handle_datagram(data: "x", gateway_ip: gateway_ip)).to eq("ACK404".b)
      expect(Downlink::PendingQueueService).not_to have_received(:poll_reply)
      expect($stdout).to have_received(:puts).with(/4\.04.*SNET-Q-DEADBEEF/)
    end

    it "NON-poll → мовчазний дроп (контракт = CON)" do
      non_request = instance_double(CoapServerPdu::Request, type: CoapServerPdu::TYPE_NON)
      allow(CoapServerPdu).to receive(:handle_telemetry_datagram).and_return(poll_result(req: non_request))

      expect(described_class.handle_datagram(data: "x", gateway_ip: gateway_ip)).to be_nil
    end

    # ⚠️ [FW.63] Приклад доти звався «CON-ретрансміт» — назва успадкована з
    # хибного твердження канону: poll-тракт Королеви ретрансміту НЕ має
    # (`coap_mid++` на кожну спробу). Те, що кеш реально закриває, — фізично
    # ДУБЛЬОВАНА датаграма: той самий MID І той самий запит.
    it "дубльована датаграма (той самий MID І той самий запит) → кеш без re-derivation" do
      gateway = create(:gateway)
      allow(Downlink::PendingQueueService).to receive(:poll_reply).once.and_return("ENVELOPE".b)
      allow(CoapServerPdu).to receive_messages(handle_telemetry_datagram: poll_result(uid: gateway.uid), build_content: "REPLY205".b)

      first  = described_class.handle_datagram(data: "x", gateway_ip: gateway_ip)
      replay = described_class.handle_datagram(data: "x", gateway_ip: gateway_ip)

      expect(replay).to eq(first)
      expect(Downlink::PendingQueueService).to have_received(:poll_reply).once
    end

    # 🔴 [FW.63] Протилежний бік того самого MID, і ціна в нього протилежна:
    # `coap_mid` живе в RAM Королеви й на ребуті стартує заново (з HRNG), а слот кешу TTL не
    # має — тож той самий номер приносить ІНШЕ питання. Віддати кеш тут означає
    # відповісти на чуже: поточний pending мовчки не доїде.
    it "пост-ребутна колізія MID (той самий MID, ІНШЕ питання) → свіжа деривація, не кеш" do
      gateway = create(:gateway)
      allow(CoapServerPdu).to receive(:build_content) { |_req, payload:| "REPLY:#{payload}".b }
      allow(Downlink::PendingQueueService).to receive_messages(ota_chunk_reply: "CHUNK".b,
                                                               poll_reply: "ENVELOPE".b)

      allow(CoapServerPdu).to receive(:handle_telemetry_datagram)
        .and_return(poll_result(uid: gateway.uid, query: { "ch" => "1" }))
      first = described_class.handle_datagram(data: "x", gateway_ip: gateway_ip)

      # Той самий MID (той самий `request`), але інший маршрут+query.
      other = result(status: :ota_chunk_fetch, gateway_uid: gateway.uid)
      allow(other).to receive_messages(request: request, query: { "ch" => "2" })
      allow(CoapServerPdu).to receive(:handle_telemetry_datagram).and_return(other)
      second = described_class.handle_datagram(data: "x", gateway_ip: gateway_ip)

      expect(second).not_to eq(first)
      expect(second).to eq("REPLY:CHUNK".b)
      expect(Downlink::PendingQueueService).to have_received(:ota_chunk_reply).once
    end

    # [SEC.38] Без чинного MAC — 4.01 ДО будь-якої derivation, і відмова не кешується:
    # справжній запит із тим самим MID мусить пройти.
    it "без чинного MAC → 4.01, derivation не торкається і відмова не кешується" do
      gateway = create(:gateway)
      allow(Downlink::PullMac).to receive(:authentic?).and_return(false)
      allow(Downlink::PendingQueueService).to receive(:poll_reply)
      allow(CoapServerPdu).to receive_messages(handle_telemetry_datagram: poll_result(uid: gateway.uid), build_ack: "ACK401".b)

      expect(described_class.handle_datagram(data: "x", gateway_ip: gateway_ip)).to eq("ACK401".b)
      expect(CoapServerPdu).to have_received(:build_ack).with(request, code: CoapServerPdu::CODE_UNAUTHORIZED)
      expect(Downlink::PendingQueueService).not_to have_received(:poll_reply)
      expect(CoapGate::REPLY_CACHE[gateway.uid]).to be_nil
      expect($stdout).to have_received(:puts).with(/4\.01.*#{gateway.uid}/)
    end

    # [ARCH.75 · ARCH.109] Мітка «прийшла по накази»: MAC свіжості не несе, тож живості вона не рухає.
    describe "мітка poll-а" do
      let(:silent_since) { 3.hours.ago.change(usec: 0) }
      let(:gateway) { create(:gateway, state: :faulty, last_seen_at: silent_since) }
      let(:now) { Time.current.change(usec: 0) }

      before do
        allow(Downlink::PendingQueueService).to receive_messages(poll_reply: "ENVELOPE".b, ota_chunk_reply: "CHUNK".b)
        allow(CoapServerPdu).to receive_messages(build_content: "REPLY205".b, build_ack: "ACK401".b)
      end

      def receive_poll(from: poll_result(uid: gateway.uid), at: now)
        allow(CoapServerPdu).to receive(:handle_telemetry_datagram).and_return(from)
        described_class.handle_datagram(data: "x", gateway_ip: gateway_ip, timestamp: at)
        gateway.reload
      end

      it "чинний HMAC ставить її моментом poll-а і не чіпає ні живості, ні стану" do
        expect(receive_poll).to have_attributes(last_poll_at: now, last_seen_at: silent_since, state: "faulty")
        # Рядок цитує P0 `sn-alert-gateway-faulty`: за ним черговий вирішує, їхати чи лікувати ключ.
        expect($stdout).to have_received(:puts).with(a_string_including("Poll #{gateway.uid}:"))
      end

      it "без чинного MAC мітки немає" do
        allow(Downlink::PullMac).to receive(:authentic?).and_return(false)

        expect(receive_poll.last_poll_at).to be_nil
        expect($stdout).not_to have_received(:puts).with(a_string_including("Poll "))
      end

      it "ota-фетч її не ставить — черги наказів він не забирає" do
        chunk = result(status: :ota_chunk_fetch, gateway_uid: gateway.uid)
        allow(chunk).to receive_messages(request: request, query: { "ch" => "1" })

        expect(receive_poll(from: chunk).last_poll_at).to be_nil
      end

      # Повтор останнього poll-а віддає кеш відповіді, тож мітку він не освіжає.
      it "повтор тієї самої датаграми її не рухає" do
        receive_poll

        expect(receive_poll(at: now + 1.hour).last_poll_at).to eq(now)
      end
    end

    it "порожня derivation (нема KEYC) → 4.04" do
      gateway = create(:gateway)
      allow(Downlink::PendingQueueService).to receive(:poll_reply).and_return(nil)
      allow(CoapServerPdu).to receive_messages(handle_telemetry_datagram: poll_result(uid: gateway.uid), build_ack: "ACK404".b)

      expect(described_class.handle_datagram(data: "x", gateway_ip: gateway_ip)).to eq("ACK404".b)
    end
  end
end
