# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe AlertMailer, type: :mailer do
  describe "#critical_notification" do
    subject(:mail) { described_class.with(alert: alert).critical_notification }

    let(:organization) { create(:organization, billing_email: "ops@forest.ua") }
    let(:cluster) { create(:cluster, organization: organization) }
    let(:alert) { create(:ews_alert, :fire, cluster: cluster) }

    it "sends to the organization billing email" do
      expect(mail.to).to eq([ "ops@forest.ua" ])
    end

    # Літерал навмисний. Раніше тут стояло `alert.alert_type.humanize` — тобто
    # спека рахувала очікування ТИМ САМИМ методом, що й код, і тому не бачила,
    # що тема листа взагалі не ходить через локаль. Пін доводить, що мітка
    # приходить із `alerts.types.*`, а не з `humanize`-фолбеку.
    it "includes the localized alert-type label and cluster name in the subject" do
      expect(mail.subject).to include("Fire Detected")
      expect(mail.subject).not_to include("Fire detected")
      expect(mail.subject).to include(cluster.name)
    end

    it "includes the S-NET prefix in the subject" do
      expect(mail.subject).to include("[S-NET]")
    end

    # Адресат — `billing_email`, за яким акаунта може не бути: лист мусить сам сказати, ЩО горить і де. Сто дерев
    # доти давали сто листів, які різнились лише градусами.
    describe "what a reader without an account needs to act" do
      let(:body) { mail.text_part.decoded }
      let(:tree) { create(:tree, cluster: cluster, latitude: 49.41123, longitude: 31.82456) }
      let(:alert) { create(:ews_alert, :fire, cluster: cluster, tree: tree) }

      it "names the node, its coordinates and the address of the alert" do
        expect(body).to include("Node: #{tree.did}", "Coordinates: 49.41123, 31.82456",
                                Rails.application.routes.url_helpers.alert_url(alert, host: "example.com"))
      end

      # Центр кластера за місце дерева не видаємо: це різні точки за кілометри одна від одної.
      it "labels the cluster centre as such when the tree has no position of its own" do
        tree.update!(latitude: nil, longitude: nil)
        cluster.update!(geojson_polygon: { "type" => "Polygon",
                                           "coordinates" => [ [ [ 31.0, 49.0 ], [ 32.0, 49.0 ], [ 32.0, 50.0 ], [ 31.0, 50.0 ] ] ] })

        expect(body).to include("Cluster centre: 49.5, 31.5")
        expect(body).not_to include("Coordinates:")
      end

      # «Королеви не чути» — виїзд до самої Королеви, а центр ділянки від неї за кілометри.
      it "sends the reader to the Queen the alert names" do
        cluster.update!(geojson_polygon: { "type" => "Polygon",
                                           "coordinates" => [ [ [ 31.0, 49.0 ], [ 32.0, 49.0 ], [ 32.0, 50.0 ], [ 31.0, 50.0 ] ] ] })
        queen = create(:gateway, cluster: cluster, latitude: 49.41123, longitude: 31.82456)
        silent = create(:ews_alert, cluster: cluster, tree: nil, severity: :critical, alert_type: :queen_offline,
                                    message_key: "queen_silent",
                                    message_params: { "uid" => queen.uid, "silent_for_min" => 90, "last_seen_at" => "2026-12-17T11:30:00Z" })
        text = described_class.with(alert: silent).critical_notification.text_part.decoded

        expect(text).to include("Node: #{queen.uid}", "Coordinates: 49.41123, 31.82456")
        expect(text).not_to include("Cluster centre:")
      end

      it "renders a cluster-level alert without a node line or invented coordinates" do
        cluster.update!(geojson_polygon: nil)
        clusterwide = create(:ews_alert, cluster: cluster, tree: nil, severity: :critical,
                                         alert_type: :queen_offline, message_key: "queen_silent")
        text = described_class.with(alert: clusterwide).critical_notification.text_part.decoded

        expect(text).to include("Queen Offline") # ліхтар: лист зібрано
        expect(text).not_to match(/Node:|Coordinates:|Cluster centre:/)
      end

      it "dates the alert in the time zone of the site" do
        alert.update_columns(created_at: Time.utc(2026, 12, 17, 13, 2))

        expect(body).to include("Time: 17.12.26 // 15:02 EET")
      end

      # Проза тривоги несе власний момент — у листі він мусить говорити тим самим годинником.
      it "speaks one clock: the moment inside the message is the site's too" do
        silent = create(:ews_alert, cluster: cluster, tree: nil, severity: :critical, alert_type: :queen_offline,
                                    message_key: "queen_silent",
                                    message_params: { uid: "Q1", silent_for_min: 90, last_seen_at: "2026-12-17T11:30:00Z" })
        silent.update_columns(created_at: Time.utc(2026, 12, 17, 13, 2))
        text = described_class.with(alert: silent).critical_notification.text_part.decoded

        expect(text).to include("17.12.26 // 13:30 EET", "17.12.26 // 15:02 EET")
        expect(text).not_to match(/T\d\d:|\dZ|UTC/)
      end

      # Стара тривога, під якою загорілось удруге, датована місяцем раніше, а пізно оброблений кадр — годинами пізніше.
      it "dates a fire by its own moment, not by the moment the row was written" do
        fire = create(:ews_alert, :fire, cluster: cluster, tree: tree, created_at: Time.utc(2026, 7, 1, 9, 0),
                                         message_params: { temperature_c: 78, fire_limit: 60, crossed_at: "2026-08-20T23:30:00Z" })

        expect(described_class.with(alert: fire).critical_notification.text_part.decoded).to include("Time: 21.08.26 // 02:30 EEST")
      end

      # ⚖️ 2026-12-01 «платформу-як-послугу» знято з місії, тож підпис її не обіцяє.
      it "signs with the name alone" do
        expect(body.lines.map(&:strip).reject(&:empty?).last).to eq("Silken Net")
      end

      # HTML-частина складена з рядків текстової, а там екранувати нічого: назву кластера пише людина.
      it "says the same in HTML, with a live link and the cluster's name as text" do
        cluster.update!(name: "<b>Pine</b> & Co")
        html = mail.html_part.decoded

        expect(body).to include("Cluster: <b>Pine</b> & Co")
        expect(html).to include("Node: #{tree.did}", "Cluster: &lt;b&gt;Pine&lt;/b&gt; &amp; Co")
        expect(Nokogiri::HTML5(html).at_css("a")["href"]).to eq(Rails.application.routes.url_helpers.alert_url(alert, host: "example.com"))
      end
    end

    # ⚖️ [E.20, делеговано founder-ом 2026-12-25] Повернена тривога їде тим самим листом, але за нову подію себе не видає.
    describe "an alert opened again because the record that closed it was corrected" do
      let(:alert) do
        create(:ews_alert, :fire, cluster: cluster, created_at: Time.utc(2026, 12, 20, 7), resolution_log: [
          { "key" => "maintenance_restored", "params" => { "record_id" => 17 }, "at" => "2026-12-21T09:00:00Z" },
          { "key" => "maintenance_withdrawn", "params" => { "record_id" => 17 }, "at" => "2026-12-24T12:00:00Z" }
        ])
      end

      it "says in both parts when it happened, when it was closed and why it is open" do
        expect(mail.subject).to eq("🚨 [S-NET] Critical alert open again: Fire Detected — #{cluster.name}")
        expect([ mail.text_part, mail.html_part ].map(&:decoded))
          .to all(include("CRITICAL ALERT OPEN AGAIN", "not a new event: it dates from 20.12.26 // 09:00 EET",
                          "Maintenance record #17 closed the alert on 21.12.26 // 11:00 EET", "no longer explains that closing"))
      end

      it "says it in the organization's language" do
        organization.update!(locale: "uk")

        expect(mail.subject).to include("Критична тривога знову відкрита: Виявлено пожежу")
        expect(mail.text_part.decoded).to include("вона сталася 20.12.26 // 09:00 EET", "закрив 21.12.26 // 11:00 EET запис обслуговування #17")
        expect(Nokogiri::HTML5(mail.html_part.decoded).at_css("html")["lang"]).to eq("uk")
      end

      # Новина — вже вогонь, і речення про виправлений запис ховало б його.
      it "is an ordinary alarm once a new fire has been announced in the same row" do
        alert.update!(attributes_for(:ews_alert, :fire_recurred, crossed_at: Time.utc(2026, 12, 24, 13)).slice(:message_key, :message_params, :announced_at))

        expect(mail.subject).to eq("🚨 [S-NET] Critical alert: Fire Detected — #{cluster.name}")
        expect(mail.text_part.decoded).to include("CRITICAL ALERT — S-NET", "Time: 24.12.26 // 15:00 EET")
        expect(mail.text_part.decoded).not_to include("not a new event")
      end
    end

    # 🔴 [ARCH.59] Лист чекає в повторах SMTP до двадцяти діб, а тривогу за цей час закривають.
    describe "an alert closed before the letter leaves" do
      it "sends nothing" do
        alert.resolve!

        expect { mail.deliver_now }.not_to change { ActionMailer::Base.deliveries.size }
      end

      it "still sends for an active one" do
        expect { mail.deliver_now }.to change { ActionMailer::Base.deliveries.size }.by(1)
      end
    end

    # 🔴 Лист — єдиний зовнішній канал критичної тривоги, а відмова зʼєднання з SMTP була німа: як ВИНЯТОК ці
    # класи Sentry виключає (шум RPC), а DeadSet заговорив би за двадцять діб.
    describe "an SMTP server that does not answer" do
      before do
        ApplicationMailer::FAILURE_REPORTED_AT.clear
        allow(Sentry).to receive(:capture_message)
      end

      [ Net::OpenTimeout, Net::ReadTimeout, Errno::ECONNREFUSED, Errno::ECONNRESET ].each do |failure|
        it "reports #{failure} as a message and re-raises it for the retry" do
          expect(Sentry.configuration.exception_class_allowed?(failure.new)).to be(false) # передумова: винятком — німий
          allow_any_instance_of(Mail::Message).to receive(:deliver).and_raise(failure)

          expect { mail.deliver_now }.to raise_error(failure)

          expect(Sentry).to have_received(:capture_message)
            .with("smtp: #{failure.name}", hash_including(level: :error)).once
        end
      end

      # Відмова сервера: сам текст помилки — адреса людини, тож далі йдуть лише клас і код.
      it "reports a refused recipient by class and status, without the address" do
        refusal = Net::SMTPFatalError.new(Net::SMTP::Response.new("550", "550 5.1.1 <ops@forest.ua>: Recipient address rejected"))
        expect(Sentry.configuration.exception_class_allowed?(refusal)).to be(false)
        allow_any_instance_of(Mail::Message).to receive(:deliver).and_raise(refusal)

        expect { mail.deliver_now }.to raise_error(refusal)

        expect(Sentry).to have_received(:capture_message).once do |message, **options|
          expect(message).to eq("smtp: Net::SMTPFatalError")
          expect(options.dig(:extra, :status)).to eq("550")
          expect([ message, options ].inspect).not_to include("ops@forest.ua")
        end
      end

      # Повтори одного листа — до чотирнадцяти подій на добу, а мертвий SMTP бʼє по всіх листах одразу.
      it "speaks once an hour per class, however many letters fail" do
        failure = Net::OpenTimeout
        allow_any_instance_of(Mail::Message).to receive(:deliver) { raise failure }
        attempt = -> { expect { described_class.with(alert: alert).critical_notification.deliver_now }.to raise_error(failure) }

        3.times { attempt.call }
        expect(Sentry).to have_received(:capture_message).once

        failure = Errno::ECONNREFUSED
        attempt.call
        expect(Sentry).to have_received(:capture_message).twice

        travel(ApplicationMailer::FAILURE_REPORT_INTERVAL + 1.second) { attempt.call }
        expect(Sentry).to have_received(:capture_message).exactly(3).times
      end

      # Прод іде через джобу, а вона кличе обробник удруге — вже на класі мейлера.
      it "reports once per attempt through the delivery job and never names the recipient" do
        allow_any_instance_of(Mail::Message).to receive(:deliver).and_raise(Net::OpenTimeout)

        expect do
          ActionMailer::MailDeliveryJob.perform_now("AlertMailer", "critical_notification", "deliver_now",
                                                    args: [], params: { alert: alert })
        end.to raise_error(Net::OpenTimeout)

        expect(Sentry).to have_received(:capture_message).once
        expect(Sentry).not_to have_received(:capture_message).with(a_string_including("ops@forest.ua"), any_args)
      end
    end

    # [I18N.1] Тут локаль ОРГАНІЗАЦІЇ, а не користувача: лист іде на
    # `billing_email`, за яким може не стояти жоден User-запис. Це не дублювання
    # `users.locale` — це інший адресат.
    describe "recipient locale" do
      it "falls back to the default locale when the organization has no preference" do
        organization.update!(locale: nil)

        expect(mail.subject).to include("Critical alert")
        expect(mail.text_part.decoded).to include("CRITICAL ALERT")
      end

      # Заразом доводить, що локаль дістає й `alert_title`: він резолвиться через
      # `I18n.t` у момент рендеру, тож до цієї роботи виходив АНГЛІЙСЬКИМ усередині
      # українського тіла — двомовний лист, у якому симптом видно лише цілком.
      it "renders subject AND the alert-type label in the organization's locale" do
        organization.update!(locale: "uk")

        expect(mail.subject).to include("Критична тривога")
        expect(mail.subject).to include("Виявлено пожежу")
        expect(mail.text_part.decoded).to include("КРИТИЧНА ТРИВОГА")
      end
    end
  end
end
