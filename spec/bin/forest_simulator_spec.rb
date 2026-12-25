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

  before do
    allow(CoapClient).to receive(:put) do |url, payload, **|
      sent << [ url, payload ]
      nil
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

  it "у CCM-ері відмовляється одразу, а не шле батчі, з яких не ляже жоден рядок" do
    plant
    ENV["TELEMETRY_CCM_ENABLED"] = "true"

    expect { one_turn }.to output(/CCM/).to_stderr
    expect(sent).to be_empty
  end
end
