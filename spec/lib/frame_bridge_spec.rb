# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# Увесь шлях щабля 3 (RUNBOOK §6, «День першого кадру», (8)): журнал термінала → датаграма на 127.0.0.1 → `CoapGate` →
# справжній `UnpackTelemetryWorker` → рядок. Підставлено лише процес демона — потоком.
RSpec.describe FrameBridge do
  # Кадр зібраного образу з моделі чипа і ключ, яким його запечатано (`00_07` FW.70), — байти не нашого білдера.
  let(:day_key) { "0f1e2d3c4b5a69788796a5b4c3d2e1f0" }
  let(:frame)   { "7254CF87003EB741EC398BB048A7CA25BD1C8A5BE6DDE7D563B76C44D565" }
  let(:counter) { 4_110_145 }
  let(:chip)    { "0039002A3038511738343534" } # UID тієї ж моделі: DID кадру виводиться з нього
  let(:new_key) { "0123456789abcdef0123456789abcdef" }
  let(:io)      { StringIO.new }

  # Кістяк — справжній журнал: `script` і miniterm проти несправжнього модема. Людина набирала, поки модем друкував («AT»
  # посеред «SNR»), потім висмикнула USB (хвіст кадру — уже слово «Exception», і «E» в ньому теж шістнадцяткова). Луну
  # посеред RSSI, кадр без лапок і половини без пари дописано рукою.
  let(:recorded) do
    <<~JOURNAL.b.gsub("\n", "\r\r\n")
      --- Miniterm on /dev/cu.usbserial-1410  9600,8,N,1 ---
      AT+MODE=TEST+INFO: Input timeout
      +MODE: TEST
      AT+TEST=RXLRPKT
      +TEST: RXLRPKT
      \xEF\xBF\xBD\xFF\xE2\x90\x80\xE2\x90\x9B[0m
      +TEST: LEN:16, RSSI:-46, SNR:12
      +TEST: RX "9FE01E052C208D6DA4F7543C078D7480"
      +TEST: LEN:30, RSSI:-47, SATNR:11
      +TEST: RX "#{frame}"
      +TEST: LEN:30, RSSI:-4A8, SNR:12
      +TEST: RX "#{sealed(counter + 1)}"
      +TEST: LEN:4, RSSI:-99, SNR:-7
      +TEST: RX DEADBEEF
      +TEST: RX "
      +TEST: LEN:30, RSSI:-49, SNR:10
      +TEST: LEN:30, RSSI:-47, SNR:12
      +TEST: RX "7254CF87003EException in thread rx:
    JOURNAL
  end

  before do
    ENV["TELEMETRY_CCM_ENABLED"] = "true"
    allow(CoapGate).to receive(:puts)
  end

  def heard(hex, rssi: -47)
    "\r\r\n+TEST: LEN:#{hex.size / 2}, RSSI:#{rssi}, SNR:12\r\r\n+TEST: RX \"#{hex}\"\r\r\n"
  end

  # Той самий вимір тієї ж плати під іншим номером чи ключем.
  def sealed(number, key: day_key)
    air   = [ frame ].pack("H*")
    whose = { did_bytes: air[0, 4], gossip_ts_lsb: air.getbyte(4) }
    plain = Cryptography::LoraCcm.decrypt(key: [ day_key ].pack("H*"), frame_counter: counter,
                                          ciphertext: air[8, 14], mic: air[22, 8], **whose)
    body  = Cryptography::LoraCcm.encrypt(key: [ key ].pack("H*"), frame_counter: number, plaintext: plain, **whose)
    (air[0, 5] + [ number ].pack("N")[1..] + body.join).unpack1("H*").upcase
  end

  def with_gate
    gate = UDPSocket.new.tap { |socket| socket.bind("127.0.0.1", 0) }
    ENV["COAP_PORT"] = gate.addr[1].to_s
    daemon = Thread.new do
      loop do
        data, sender = gate.recvfrom(CoapGate::MAX_PACKET_SIZE)
        reply = CoapGate.handle_datagram(data: data, gateway_ip: sender[3])
        UnpackTelemetryWorker.drain
        gate.send(reply, 0, sender[3], sender[1])
      end
    end
    yield
  ensure
    daemon&.kill
    gate&.close
  end

  # `keys` — рядки, які дописує крок (4): по одному на кожну прошивку.
  def run_bridge(journal, keys: [ day_key ])
    Dir.mktmpdir do |dir|
      File.binwrite("#{dir}/rx.txt", journal)
      File.write("#{dir}/kadr-keys.txt", keys.map { |key| "K=#{key}; KB=#{'0' * 32}\n" }.join)
      described_class.run("#{dir}/rx.txt", keys: "#{dir}/kadr-keys.txt", io: io)
    end
    io.string
  end

  def bridge(...) = with_gate { run_bridge(...) }

  it "кладе кадр рядком, а решту журналу називає й пропускає" do
    output = bridge(recorded)

    row = TelemetryLog.sole
    expect(row).to have_attributes(raw_record: [ frame ].pack("H*"), frame_counter: counter, rssi: -47, voltage_mv: 3302,
                                   temperature_c: 22, reset_cause: "pin", leaf_version: 2, time_unsynced_fallback: true,
                                   queen_uid: described_class::GATEWAY_UID)
    expect(row.tree).to have_attributes(did: "SNET-7254CF87", status: "dormant")
    expect(row.gateway).to be_maintenance # обох сторож тиші не судить
    expect(output.lines.map(&:chomp)).to eq([
      "16 Б, -46 дБм: hello або еталон — серверу не шлю",
      "30 Б, -47 дБм, FC #{counter}: 2.04, рядок voltage_mv=3302 temperature_c=22.0 leaf_version=2 time_unsynced_fallback=true",
      "обірваний рядок — пропущено",
      "4 Б, -99 дБм: не наш кадр — серверу не шлю",
      *[ "обірваний рядок — пропущено" ] * 3
    ])
    expect(CoapGate).to have_received(:puts).with(/Пакет від #{described_class::GATEWAY_UID} прийнято \(48б\)/).once
  end

  it "повтор кадру — «уже прийнятий», без другого рядка; другий прохід мосту — теж" do
    rejected = SilkenNet::Metrics::TELEMETRY_CCM_FC_REPLAY_REJECTED_TOTAL

    expect { bridge(heard(frame) + heard(sealed(counter + 1)) + heard(frame, rssi: -13)) }.to change(rejected, :get).by(1)
    expect(io.string.lines.last).to eq("30 Б, -13 дБм, FC #{counter}: 2.04, уже прийнятий\n")

    expect { bridge(heard(frame) + heard(sealed(counter + 1))) }.to change(rejected, :get).by(2)
    expect(TelemetryLog.all.map(&:frame_counter)).to contain_exactly(counter, counter + 1)
  end

  # Після `fc_degraded`, кроку (6), номер випадковий, тож сервер має право відкинути його вікном повтору.
  it "свій кадр, який сервер відкинув, називає і йде далі: повтор після нього теж дістає вирок" do
    allow(described_class).to receive(:sleep)

    expect { bridge(heard(frame) + heard(sealed(2_000_001)) + heard(frame)) }
      .to change(SilkenNet::Metrics::TELEMETRY_CCM_FC_REPLAY_REJECTED_TOTAL, :get).by(2)

    expect(TelemetryLog.sole.frame_counter).to eq(counter)
    expect(io.string.lines.last(2)).to eq([
      "30 Б, -47 дБм, FC 2000001: 2.04, рядка за 20 с немає — причина в log/test.log\n",
      "30 Б, -47 дБм, FC #{counter}: 2.04, уже прийнятий\n"
    ])
    expect { bridge(heard(sealed(2_000_001))) }.not_to raise_error # і новий журнал, що з такого кадру починається
  end

  it "кадр чужим ключем їде як усі, а рядка не дає: MIC судить сервер" do
    expect { bridge(heard(sealed(counter + 1, key: "ff" * 16)) + heard(frame)) }
      .to change { SilkenNet::Metrics::TELEMETRY_CCM_MIC_FAIL_TOTAL.get(labels: { attested: false }) }.by(1)

    expect(TelemetryLog.sole.frame_counter).to eq(counter)
    expect(io.string).to include("FC #{counter + 1}: 2.04, ключ дня не відкриває — рядка не буде")
  end

  describe "у базі вже інший ключ" do
    def in_base
      key = HardwareKey.find_by!(device_uid: "SNET-7254CF87")
      [ key.aes_key_hex, key.previous_aes_key_hex, key.epoch, TelemetryLog.count, Gateway.count ]
    end

    # Справжні резолвер і сесія конвеєра 1.3; підставлено лише CLI.
    def conveyor(**placement)
      tree     = FactoryFlashing::TreeResolver.resolve!(uid_hex: chip, **placement)
      operator = create(:user, :super_admin)
      session  = create(:provisioning_session, :supervisor_approved, device_uid: tree.did, operator: operator,
                        supervisor: create(:user, :admin, organization: operator.organization))
      readout  = FactoryFlashing::Executor::Result.new(command: "", stdout: "0x1FFF7590 : #{chip.scan(/.{8}/).join(' ')}", status: 0)
      FactoryFlashing::Session.run(
        session: session,
        executor: instance_double(FactoryFlashing::Executor, dry_run?: false, run: nil, results: [ readout ]),
        master_key_source: instance_double(FactoryFlashing::MasterKeySource::EnvAdapter, fetch_master_key: "master")
      )
    end

    # Перепрошита плата лічить кадри наново, а `script -a` дописує в той самий журнал.
    it "нова прошивка: дерево дістає новий ключ і нову епоху, тож кадр із меншим номером лягає, а старий — удруге ні" do
      bridge(heard(frame))

      bridge(heard(frame) + heard(sealed(7, key: new_key)), keys: [ day_key, new_key ])

      expect(TelemetryLog.all.map(&:frame_counter)).to contain_exactly(counter, 7)
      expect(io.string.lines.last(2)).to match([ /FC #{counter}: 2\.04, уже прийнятий/, /FC 7: 2\.04, рядок / ])
    end

    it "після конвеєра той самий журнал ні рядка не додає, ні ключа заводу не чіпає" do
      journal = heard(frame) + heard(sealed(counter + 1))
      bridge(journal)
      conveyor

      expect { bridge(journal) }.not_to change { in_base }
      expect(io.string.lines.last(2)).to all(end_with("уже прийнятий\n"))
    end

    it "конвеєр був раніше за міст: нового кадру не везе, ключа заводу не чіпає" do
      conveyor(cluster_id: create(:cluster).id, tree_family_id: create(:tree_family).id)

      expect { expect { bridge(heard(frame)) }.to raise_error(described_class::Refusal, /SNET-7254CF87 .*інший ключ/) }
        .not_to change { in_base }
      expect(CoapGate).not_to have_received(:puts)
    end

    # Повернутий старий ключ дістав би нову епоху з порожнім вікном повтору: лягли б удруге не лише кадри цього журналу.
    it "старий ключ, що знову став останнім, міст не повертає" do
      bridge(heard(frame))
      bridge(heard(sealed(7, key: new_key)), keys: [ day_key, new_key ])

      expect {
        bridge(heard(frame), keys: [ new_key, day_key ])
        expect { bridge(heard(sealed(counter + 1)), keys: [ new_key, day_key ]) }
          .to raise_error(described_class::Refusal, /SNET-7254CF87 .*інший ключ/)
      }.not_to change { in_base }
    end
  end

  it "ключа дня не бачать ані вікно, ані лог" do
    log = Logger.new(written = StringIO.new)
    Rails.logger.broadcast_to(log)
    bridge(heard(frame))

    expect(written.string).to match(/INSERT INTO "hardware_keys".*SNET-7254CF87/) # лог справді бачить запис ключа
    expect(io.string + written.string).not_to match(/#{day_key}/i)
  ensure
    Rails.logger.stop_broadcasting_to(log)
  end

  describe "відмови" do
    it "ключ, що не відкриває жодного кадру, спиняє міст до бази: ключ, який писав завод, не затерто" do
      factory_key = create(:hardware_key, :for_tree, tree: create(:tree, did: "SNET-7254CF87"))

      expect { bridge(heard(frame), keys: [ "ff" * 16 ]) }
        .to raise_error(described_class::Refusal, /— 1, і жодного не відкриває останній ключ/)

      expect(HardwareKey.sole.aes_key_hex).to eq(factory_key.aes_key_hex)
      expect(CoapGate).not_to have_received(:puts)
    end

    it "немає файла ключів або рядка в ньому" do
      expect { described_class.run(__FILE__, keys: "немає/kadr-keys.txt", io: io) }
        .to raise_error(described_class::Refusal, "Немає файла «немає/kadr-keys.txt».")
      expect { bridge(heard(frame), keys: []) }.to raise_error(described_class::Refusal, /немає рядка «K=…; KB=…»/)
    end

    it "2.04 без рядка — не успіх: сервер не в CCM-ері, і решті кадрів чекати нема на що" do
      ENV["TELEMETRY_CCM_ENABLED"] = "false"
      allow(described_class).to receive(:sleep)

      expect { bridge(heard(frame) + heard(sealed(counter + 1))) }
        .to raise_error(described_class::Refusal, /FC #{counter}.* чи стоїть .*TELEMETRY_CCM_ENABLED=true/)
      expect(CoapGate).to have_received(:puts).once
    end

    it "сервера немає — а іншої адреси, ніж 127.0.0.1, міст не набере й тоді" do
      ENV["COAP_PORT"] = "5683@192.0.2.1"
      allow(CoapClient).to receive(:put).with("coap://127.0.0.1:5683/telemetry/batch/SNET-Q-0000BE4C", anything)
                                        .and_raise(CoapClient::NetworkError)

      expect { run_bridge(heard(frame)) }.to raise_error(described_class::Refusal, /мовчить: чи біжить/)
    end

    it "у production не працює, хоч би який журнал дали" do
      allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new("production"))

      expect { described_class.run("немає/rx.txt", io: io) }
        .to raise_error(described_class::Refusal, /лише на власному Mac, а тут production/)
    end
  end
end
