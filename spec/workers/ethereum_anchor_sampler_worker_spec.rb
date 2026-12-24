# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# Спостережуваність тижневого якоря у власному домі: глибини завислих печаток, газ
# гаманця, штамп свіжості. Предмет спеки — не «чи пишуться ґейджі», а чи прилад каже
# правду на станах, де брехати найлегше: рестарт, збій читання, порожній гаманець.
RSpec.describe EthereumAnchorSamplerWorker, type: :worker do
  let(:metrics) { SilkenNet::Metrics }
  let(:gas_labels) { { network: "ethereum", signer: "anchor" } }
  let(:client) { instance_double(Eth::Client) }
  let(:threshold) { Ethereum::StateAnchorService.min_balance_wei }

  before do
    allow(Web3::OracleSigner).to receive(:address_for).with(:anchor).and_return("0x" + "d" * 40)
    allow(Web3::RpcConnectionPool).to receive(:client_for).with("ALCHEMY_ETHEREUM_RPC_URL").and_return(client)
    allow(client).to receive(:get_balance).and_return(threshold * 10)

    silence_broadcasts!(:alert_notify)
    silence_broadcasts!(:alert_new, :alert_update)
  end

  def hanging_alert
    EwsAlert.create!(
      alert_type: :system_fault, severity: :critical, status: :active, message_key: "oracle_balance_low",
      message_params: { network: "ethereum", signer: "anchor", balance: "0.001000",
                        currency: "ETH", min_threshold: "0.010000", ratio: 0.1 }
    )
  end

  describe "глибини завислих печаток" do
    # Різні числа навмисно: з однаковими переплутані джерела двох ґейджів лишились би зеленими.
    it "рахує прострочений :sent і :manual_review нарізно, а свіжий :sent — ні" do
      create(:ethereum_anchor, :sent).update_column(:updated_at, 7.hours.ago)
      2.times { create(:ethereum_anchor, :sent).update_column(:status, EthereumAnchor.statuses[:manual_review]) }
      create(:ethereum_anchor, :sent) # у вікні підтвердження — не завислий

      allow(metrics::ETHEREUM_ANCHOR_STUCK_SENT_DEPTH).to receive(:set)
      allow(metrics::ETHEREUM_ANCHOR_MANUAL_REVIEW_DEPTH).to receive(:set)

      described_class.new.perform

      expect(metrics::ETHEREUM_ANCHOR_STUCK_SENT_DEPTH).to have_received(:set).with(1)
      expect(metrics::ETHEREUM_ANCHOR_MANUAL_REVIEW_DEPTH).to have_received(:set).with(2)
    end
  end

  describe "пропущені тижні (S6.6)" do
    def missed_weeks_sampled
      described_class.new.perform
      metrics::ANCHOR_MISSED_WEEKS.get
    end

    # 🔴 [ARCH.66, 2026-12-24] Доти рахував лічильник у тілі тижневої джоби: шість спроб одного
    # прогону множили розрив на шість, а наступний тиждень додавав минулий удруге — один пропуск
    # читався як 6, два — як 18. Ґейдж каже стан, тож число не залежить від того, скільки разів
    # його зняли.
    [ [ 8.days - 1.minute, 0 ], [ 8.days, 1 ], [ 14.days, 1 ], [ 15.days, 2 ], [ 36.days, 5 ] ].each do |age, weeks|
      it "#{age.in_days.round(3)} доби від останньої підтвердженої печатки — бракує #{weeks}" do
        travel_to(age.ago) { create(:ethereum_anchor, :confirmed) }

        expect([ missed_weeks_sampled, missed_weeks_sampled ]).to eq([ weeks, weeks ])
      end
    end

    # [ARCH.66] Свіжий :sent — ще не печатка: завислий, він маскував би розрив назавжди.
    it "розриву не маскують ні свіжий :sent, ні :failed" do
      travel_to(10.days.ago) { create(:ethereum_anchor, :confirmed) }
      create(:ethereum_anchor, :sent)
      create(:ethereum_anchor, :failed)

      expect(missed_weeks_sampled).to eq(1)
    end

    # Стан знято 10 діб тому, а підтверджено щойно: на L1 лежить стара печатка, і лік від
    # підтвердження сховав би це.
    it "рахує від миті, коли стан ЗНЯТО, а не коли його підтверджено" do
      travel_to(10.days.ago) { create(:ethereum_anchor, :sent) }.confirm!(1, 1)

      expect(missed_weeks_sampled).to eq(1)
    end

    # 🔴 [ARCH.66, 2026-12-24] Обидва перші якорі canopy відкотились, а ґейдж мовчав: без
    # підтвердженої печатки йому «нема від чого міряти». Є — від першої спроби broadcast.
    it "доки не підтверджено жодної, рахує від першої спроби, а перша печатка розрив закриває" do
      travel_to(22.days.ago) { create(:ethereum_anchor, :failed, nonce: 0) }
      travel_to(15.days.ago) { create(:ethereum_anchor, :failed, nonce: 1) }
      expect(missed_weeks_sampled).to eq(3)

      create(:ethereum_anchor, :confirmed, nonce: 2)
      expect(missed_weeks_sampled).to eq(0)
    end

    # Без ключа, контракту чи газу рядок до `nonce` не доходить.
    it "мовчить на слоті, де якір жодного разу не дійшов до broadcast" do
      travel_to(1.month.ago) { [ create(:ethereum_anchor), create(:ethereum_anchor, :failed) ] }

      expect(missed_weeks_sampled).to eq(0)
    end
  end

  describe "штамп свіжості" do
    it "ставиться після завершеного зрізу глибин" do
      allow(metrics::ETHEREUM_ANCHOR_SAMPLE_TIMESTAMP).to receive(:set)

      freeze_time do
        described_class.new.perform

        expect(metrics::ETHEREUM_ANCHOR_SAMPLE_TIMESTAMP).to have_received(:set).with(Time.current.to_i)
      end
    end

    # Штамп, що просунувся над незнятим виміром, свідчив би вимір, якого не було —
    # на котрому з трьох зріз не кинув би. Газ при цьому не заручник: читається.
    %i[stuck_sent status_manual_review status_confirmed].each do |scope|
      it "не просувається, коли кинув зріз #{scope}, воркер не падає, а газ читається" do
        allow(EthereumAnchor).to receive(scope).and_raise(StandardError, "db down")
        allow(metrics::ETHEREUM_ANCHOR_SAMPLE_TIMESTAMP).to receive(:set)

        expect { described_class.new.perform }.not_to raise_error

        expect(metrics::ETHEREUM_ANCHOR_SAMPLE_TIMESTAMP).not_to have_received(:set)
        expect(client).to have_received(:get_balance)
      end
    end

    # Межа гарду: газ має власний голос (лічильник помилок), тож збій читання балансу
    # штампа глибин не морозить — інакше кожен аутедж провайдера дзвонив би двічі.
    it "ставиться і тоді, коли баланс прочитати не вдалося" do
      allow(client).to receive(:get_balance).and_raise(IOError, "rpc down")
      allow(metrics::ETHEREUM_ANCHOR_SAMPLE_TIMESTAMP).to receive(:set)

      described_class.new.perform

      expect(metrics::ETHEREUM_ANCHOR_SAMPLE_TIMESTAMP).to have_received(:set)
    end
  end

  describe "газ гаманця якоря" do
    it "пише баланс і відношення до порога під парою ethereum/anchor" do
      allow(metrics::ORACLE_BALANCE).to receive(:set)
      allow(metrics::ORACLE_BALANCE_RATIO).to receive(:set)

      described_class.new.perform

      expect(metrics::ORACLE_BALANCE).to have_received(:set).with(threshold * 10, labels: gas_labels)
      expect(metrics::ORACLE_BALANCE_RATIO).to have_received(:set).with(10.0, labels: gas_labels)
    end

    it "піднімає один алерт нижче порога і не дублює його на наступному зрізі" do
      allow(client).to receive(:get_balance).and_return(threshold / 10)

      expect { 2.times { described_class.new.perform } }
        .to change { EwsAlert.where(message_key: "oracle_balance_low").count }.by(1)

      # Усі параметри, які інтерполює шаблон алерту: загублений ключ ламав би текст мовчки.
      alert = EwsAlert.find_by!(message_key: "oracle_balance_low")
      expect(alert.message_params).to include(
        "network" => "ethereum", "signer" => "anchor", "currency" => "ETH",
        "balance" => "0.001000", "min_threshold" => "0.010000", "ratio" => 0.1
      )
    end

    it "закриває висячий алерт, коли баланс повернувся над поріг" do
      alert = hanging_alert

      described_class.new.perform

      expect(alert.reload.status).to eq("resolved")
      expect(alert.resolution_log.last["key"]).to eq("oracle_balance_recovered")
    end

    it "не чіпає алерт іншої пари" do
      other = EwsAlert.create!(
        alert_type: :system_fault, severity: :critical, status: :active, message_key: "oracle_balance_low",
        message_params: { network: "polygon", signer: "minter", balance: "0.010000",
                          currency: "MATIC", min_threshold: "0.050000", ratio: 0.2 }
      )

      described_class.new.perform

      expect(other.reload.status).to eq("active")
    end

    # 🔴 Збій читання — не вимір. Нуль у ґейджі читався б як «гаманець порожній», а
    # закритий алерт — як «баланс відновлено»; жодного з двох ми не міряли.
    context "when the balance could not be read" do
      before { allow(client).to receive(:get_balance).and_raise(IOError, "rpc down") }

      it "не пише ґейджів і подає власний голос лічильником" do
        allow(metrics::ORACLE_BALANCE).to receive(:set)
        allow(metrics::ORACLE_BALANCE_RATIO).to receive(:set)
        allow(metrics::TREASURY_CHECK_ERRORS_TOTAL).to receive(:increment)

        described_class.new.perform

        expect(metrics::ORACLE_BALANCE).not_to have_received(:set)
        expect(metrics::ORACLE_BALANCE_RATIO).not_to have_received(:set)
        expect(metrics::TREASURY_CHECK_ERRORS_TOTAL)
          .to have_received(:increment).with(labels: gas_labels)
      end

      it "лишає висячий алерт про порожній гаманець активним" do
        alert = hanging_alert

        described_class.new.perform

        expect(alert.reload.status).to eq("active")
      end
    end

    # Правило каже «не виходить», а не «раз не вийшло»: три збої за годину. Рахуємо так, як рахує воно: приріст рядів за
    # вікно, дотягнутий до країв вікна; ряд, якого на початку вікна не було, народжується одразу одиницею.
    describe "правило sn-alert-treasury-check-errors" do
      let(:counter) { metrics::TREASURY_CHECK_ERRORS_TOTAL.then { |c| c.class.new(c.name, docstring: c.docstring, labels: c.labels) } }
      let(:models) do
        YAML.safe_load(Rails.root.join("deploy/grafana/alerts/silkennet-alerts.yaml").read, aliases: true)
            .fetch("groups").flat_map { |group| group.fetch("rules") }
            .find { |rule| rule["uid"] == "sn-alert-treasury-check-errors" }.fetch("data").map { |datum| datum.fetch("model") }
      end
      let(:threshold_of_rule) { models.filter_map { |model| model.dig("conditions", 0, "evaluator", "params", 0) }.sole }
      let(:window) { models.filter_map { |model| model["expr"] }.sole[/\[(\d+)h\]/, 1].to_i.hours }

      before do
        stub_const("SilkenNet::Metrics::TREASURY_CHECK_ERRORS_TOTAL", counter)
        described_class.new.publish_state # старт job-процесу, ще до першого скрейпу
      end

      def fail_with(*errors)
        errors.each do |error|
          allow(client).to receive(:get_balance).and_raise(error)
          described_class.new.perform
        end
      end

      def increase_over
        before = counter.values.dup
        yield
        growth = counter.values.sum { |labels, value| value - before.fetch(labels, 1) }
        growth * window / (window - 2 * 15.seconds) # скрейп кожні 15 с (`deploy/alloy/config.alloy`)
      end

      it "мовчить про два збої, хоч би скільки їх було до того" do
        fail_with(IOError)

        expect(increase_over { fail_with(IOError, IOError) }).to be_between(2.0001, threshold_of_rule)
      end

      it "бачить кожен збій із першого, навіть коли щоразу падає інакше" do
        expect(increase_over { fail_with(IOError, Timeout::Error, SocketError) }).to be > threshold_of_rule
      end
    end

    # Лічильник «не прочитано» — про читання й лише про нього: збій запису алерту під цим
    # іменем слав би оператора перевіряти RPC, коли баланс якраз прочитано. Такий збій
    # не ковтається: він летить у Sidekiq, і голосом стає сама джоба.
    it "збій запису алерту летить із воркера і не рахується збоєм читання" do
      allow(client).to receive(:get_balance).and_return(threshold / 10)
      allow(EwsAlert).to receive(:oracle_balance_low!).and_raise(ActiveRecord::StatementInvalid, "db down")
      allow(metrics::TREASURY_CHECK_ERRORS_TOTAL).to receive(:increment)
      allow(metrics::ORACLE_BALANCE).to receive(:set)
      allow(metrics::ETHEREUM_ANCHOR_SAMPLE_TIMESTAMP).to receive(:set)

      expect { described_class.new.perform }.to raise_error(ActiveRecord::StatementInvalid)

      # Штамп глибин уже стоїть: газ іде ПІСЛЯ нього, тож його збій штампа не забирає.
      expect(metrics::ETHEREUM_ANCHOR_SAMPLE_TIMESTAMP).to have_received(:set)
      expect(metrics::TREASURY_CHECK_ERRORS_TOTAL).not_to have_received(:increment).with(labels: gas_labels)
      expect(metrics::ORACLE_BALANCE).to have_received(:set).with(threshold / 10, labels: gas_labels)
    end

    # Поріг, виставлений у нуль, — «мінімуму не задано»: відношення до порога не існує
    # (і ділити нема на що), а будь-який виміряний баланс закриває висячу тривогу.
    it "без порога пише лише баланс і закриває висячий алерт" do
      allow(Ethereum::StateAnchorService).to receive(:min_balance_wei).and_return(0)
      allow(client).to receive(:get_balance).and_return(1)
      allow(metrics::ORACLE_BALANCE).to receive(:set)
      allow(metrics::ORACLE_BALANCE_RATIO).to receive(:set)
      alert = hanging_alert

      described_class.new.perform

      expect(metrics::ORACLE_BALANCE).to have_received(:set).with(1, labels: gas_labels)
      expect(metrics::ORACLE_BALANCE_RATIO).not_to have_received(:set)
      expect(alert.reload.status).to eq("resolved")
    end

    # Роль без жодного бекенду підпису — якір на цьому слоті не активовано: серії немає,
    # тривоги немає. Порожній гаманець і відсутній гаманець — різні стани.
    it "мовчить, коли якір на слоті не активовано" do
      allow(Web3::OracleSigner).to receive(:address_for).with(:anchor).and_return(nil)
      allow(metrics::ORACLE_BALANCE).to receive(:set)

      expect { described_class.new.perform }.not_to change(EwsAlert, :count)

      expect(metrics::ORACLE_BALANCE).not_to have_received(:set)
      expect(client).not_to have_received(:get_balance)
    end
  end

  it "стоїть у розкладі кожні 15 хвилин у черзі якоря" do
    schedule = YAML.load_file(Rails.root.join("config/sidekiq.yml"), permitted_classes: [ Symbol ], aliases: true)
                   .dig(:scheduler, :schedule)
    entry = schedule.values.find { |job| job["class"] == described_class.name }

    expect(entry).to include("cron" => "*/15 * * * *")
    expect(described_class.sidekiq_options["queue"]).to eq("web3_low")
  end
end
