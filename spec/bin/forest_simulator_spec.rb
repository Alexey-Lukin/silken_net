# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# Виконується сам скрипт, один оберт: пауза між батчами тут — Ctrl-C оператора. Підставлено лише сокет; батч, що мав
# піти в нього, обробляє справжній `UnpackTelemetryWorker`.
# ⚠️ Текст виконується, а не вантажиться файлом: завантажений скрипт SimpleCov рахував би в глобальну підлогу.
RSpec.describe "bin/forest_simulator" do # rubocop:disable RSpec/DescribeClass
  let(:script) { Rails.root.join("bin/forest_simulator") }
  let(:queen)  { create(:gateway).tap { |gateway| create(:hardware_key, device_uid: gateway.uid) } }
  let(:sent)   { [] }
  let(:reply)  { CoapClient::Response.new(success?: true, code: 0x44, class_string: "2.04") }

  before do
    ENV["TELEMETRY_CCM_ENABLED"] = "true"
    allow(CoapClient).to receive(:put) do |url, payload, **|
      sent << [ url, payload ]
      reply
    end
  end

  def one_turn
    Module.new { def self.sleep(*) = raise(Interrupt) }.module_eval(script.read, script.to_s, 1)
  rescue SystemExit
    nil
  end

  def land_sent_batch
    url, payload = sent.sole
    UnpackTelemetryWorker.new.perform(Base64.strict_encode64(payload), queen.ip_address, File.basename(url))
  end

  def plant(cluster: queen.cluster, **attributes)
    create(:tree, cluster: cluster, **attributes).tap do |tree|
      create(:hardware_key, device_uid: tree.did, aes_key_hex: SecureRandom.hex(16).upcase)
    end
  end

  describe "за кого він говорить" do
    it "мовчить за Королеву, чий ключ атестації зареєстровано: її живість доводить лише її підпис" do
      queen.hardware_key.update!(ed25519_public_key_hex: "ab" * 32)
      plant

      expect { one_turn }.to output(/Немає жодної сідової Королеви/).to_stdout
      expect(sent).to be_empty
    end

    # Форма ключа атестації не питає, а прошивка реєструє його в базі тієї машини, де шиють плату, — тож у базі слоту
    # справжня Королева стоїть без нього.
    describe "Королева, яку завели формою", type: :request do
      it "теж не його, хоч ключа атестації ще немає" do
        cluster  = create(:cluster)
        forester = create(:user, :forester, organization: cluster.organization)
        post "/provisioning/register", as: :json,
             headers: { "Authorization" => "Bearer #{forester.generate_token_for(:api_access)}" },
             params: { provisioning: { hardware_uid: "SNET-Q-AA11BB22", device_type: "gateway", cluster_id: cluster.id,
                                       latitude: 49.4285, longitude: 32.0620 } }
        plant(cluster: cluster)

        expect(HardwareKey.find_by!(device_uid: "SNET-Q-AA11BB22").ed25519_public_key_hex).to be_nil
        expect { one_turn }.to output(/Немає жодної сідової Королеви/).to_stdout
        expect(sent).to be_empty
      end
    end

    it "не пише рядків дерева з кремнієвим паспортом, хоч воно й стоїть у кластері сідової Королеви" do
      seeded = plant
      plant(silicon_uid_hex: "0039002F3138511538323634")

      expect { one_turn }.to output.to_stdout
      land_sent_batch

      expect(TelemetryLog.distinct.pluck(:tree_id)).to eq([ seeded.id ])
    end

    it "мовчить за плату стенда: міст заводить справжнє дерево, а паспорта в кадрі немає" do
      FrameBridge.enroll("SNET-7254CF87", SecureRandom.hex(16))

      expect { one_turn }.to output(/немає активних сідових дерев/).to_stdout
      expect(sent).to be_empty
    end

    it "відмовляється на слоті production ще до першого батча" do
      plant
      ENV["DEPLOYMENT_SLOT"] = "production"

      expect { one_turn }.to output(/слоті `production`/).to_stderr
      expect(sent).to be_empty
    end
  end

  # Під відкритою ротацією сервер знімає шар попереднім ключем: новий до справжньої Королеви доїжджає лише на стенді.
  it "шифрує батч ключем, який Королева тримає зараз" do
    plant
    queen.hardware_key.update!(previous_aes_key_hex: SecureRandom.hex(32).upcase)

    expect { one_turn }.to output.to_stdout
    expect { land_sent_batch }.to change(TelemetryLog, :count).by(1)
  end

  it "звітує заводську базу без OTA, а не номер найновішого релізу" do
    create(:bio_contract_firmware, :active, :for_tree)
    plant

    expect { one_turn }.to output.to_stdout
    land_sent_batch

    expect(TelemetryLog.sole).to have_attributes("firmware_report_semantic?": true, firmware_report_contract_id: 0)
  end

  it "без CCM на сервері відмовляється одразу, а не шле батчі, з яких не ляже жоден рядок" do
    plant
    ENV.delete("TELEMETRY_CCM_ENABLED")

    expect { one_turn }.to output(/TELEMETRY_CCM_ENABLED/).to_stderr
    expect(sent).to be_empty
  end

  describe "перелік для звірки «надіслано ⊥ лягло»" do
    let(:path) { Rails.root.join("tmp/forest_ledger_#{SecureRandom.hex(4)}.csv").to_s }

    before { ENV["SIMULATOR_LEDGER"] = path }
    after  { FileUtils.rm_f(path) }

    def verdict = SilkenNet::LoadTest::FrameLedger.new(path).reconcile(now: 1.hour.from_now)

    it "кожен кадр батча, що пройшов справжній воркер, звірка знаходить у базі" do
      3.times { plant }

      expect { one_turn }.to output(/✅ Прийнято/).to_stdout
      expect(verdict).to have_attributes(judged: 3, missing: 3)

      land_sent_batch
      expect(verdict).to have_attributes(proven?: true, judged: 3, missing: 0, trees: 3)
    end

    # Викат гасить симулятор, а черга сервера тим часом стоїть: обидва кадри мусять лягти.
    it "після перезапуску рахує від переліку, тож кадр, що ще в черзі, і новий не збігаються" do
      plant

      2.times { expect { one_turn }.to output(/✅ Прийнято/).to_stdout }
      expect { sent.each { |url, payload| UnpackTelemetryWorker.new.perform(Base64.strict_encode64(payload), queen.ip_address, File.basename(url)) } }
        .to change(TelemetryLog, :count).by(2)
      expect(verdict).to be_proven
    end

    it "батч, на який сервер не відповів успіхом, доставленим не вважає" do
      reply[:success?] = false
      plant

      expect { one_turn }.to output(/❌ Не прийнято/).to_stdout
      expect(verdict).to have_attributes(judged: 0, unacknowledged: 1)
    end

    it "батч без відповіді теж лишає слід — інакше тиші сервера ніхто не побачив би" do
      allow(CoapClient).to receive(:put).and_raise(CoapClient::NetworkError, "ACK timeout")
      plant

      expect { one_turn }.to output(/Мережа/).to_stdout
      expect(verdict).to have_attributes(judged: 0, unacknowledged: 1)
    end
  end

  it "Королева, якій наказано мовчати, мовчить" do
    plant
    ENV["SIMULATOR_MUTED_QUEENS"] = queen.uid

    expect { one_turn }.to output(/🔇 Мовчать/).to_stdout
    expect(sent).to be_empty
  end

  it "за Королеву, якої в базі немає, мовчати відмовляється: друкарська помилка не сміє вдати тишу" do
    plant
    ENV["SIMULATOR_MUTED_QUEENS"] = "#{queen.uid},SNET-Q-FFFFFFFF"

    expect { one_turn }.to output(/немає SNET-Q-FFFFFFFF/).to_stderr
    expect(sent).to be_empty
  end
end
