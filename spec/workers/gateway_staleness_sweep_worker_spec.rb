# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [ARCH.54 Шар 0] Dead-man switch Королеви: тиша → faulty + queen_offline,
# повернення в ефір → recover + resolve, attest-lapse — спостереження.
RSpec.describe GatewayStalenessSweepWorker, type: :worker do
  subject(:sweep) { described_class.new.perform }

  let(:cluster) { create(:cluster) }

  # [ARCH.115] Дефолт тиші рахується від ВИМІРЯНОГО вікна живості, а не від
  # `config_sleep_interval_s`: прошивка тієї колонки не читає, тож фікстура на 10 хв
  # будувала «мертвий» шлюз, який мертвим не є. `sleep_s` лишається параметром, бо
  # частина прикладів пінить саме те, що вердикт від нього НЕ залежить.
  def silent_gateway(state: :active, silent_for: (Gateway::LIVENESS_WINDOW_S + 300).seconds, sleep_s: 60)
    create(:gateway, cluster: cluster, state: state,
                     config_sleep_interval_s: sleep_s,
                     last_seen_at: silent_for.ago)
  end

  describe "мовчазний шлюз" do
    it "переводить у faulty і створює критичний EwsAlert(queen_offline)" do
      gateway = silent_gateway

      expect { sweep }.to change { gateway.reload.state }.from("active").to("faulty")
        .and change { EwsAlert.alert_type_queen_offline.count }.by(1)

      alert = EwsAlert.alert_type_queen_offline.last
      expect(alert.cluster_id).to eq(cluster.id)
      expect(alert.severity_critical?).to be(true)
      expect(alert.message).to include(gateway.uid)
    end

    it "не дублює активний алерт того ж кластера (анти-спам guard)" do
      silent_gateway
      sweep

      # Другий прохід: шлюз уже faulty, алерт активний — нагадувати нема про що.
      expect { described_class.new.perform }
        .not_to change { EwsAlert.alert_type_queen_offline.count }
    end

    # 🔴 [ARCH.54] Доти цей приклад пінував ПРОТИЛЕЖНЕ під назвою «документована
    # стеля guard'а»: друга Королева не отримувала алерту взагалі. Дедуп-ключ був
    # вужчий за множину причин — два незалежні вердикти про два різні пристрої
    # зливались в один, і зникало саме СПОВІЩЕННЯ (у БД `faulty` ставився чесно).
    it "друга Королева ТОГО САМОГО кластера дістає ВЛАСНИЙ алерт (дедуп по uid, не по кластеру)" do
      first = silent_gateway
      sweep # перша впала → queen_offline активний

      second = silent_gateway # той самий cluster, ще active і вже прострочена

      expect { described_class.new.perform }
        .to change { EwsAlert.alert_type_queen_offline.count }.by(1)
      expect(second.reload.state).to eq("faulty")

      # Пін на СКЛАД, не на потужність: два алерти мусять називати РІЗНІ пристрої
      # — інакше «+1» задовольнив би й дубль про ту саму Королеву.
      uids = EwsAlert.alert_type_queen_offline.map { |a| a.message_params["uid"] }
      expect(uids).to contain_exactly(first.uid, second.uid)
    end

    # 🔴 Гард дедупу треба ПРОЙТИ, а не обійти. Попередник цього прикладу спершу
    # робив `sweep`, і шлюз ставав `faulty` — тобто вибував зі скоупу
    # `flag_silent_gateways`, і `create_offline_alert` не викликався ЖОДНОГО разу:
    # приклад був зелений при повністю знятому гарді. Тому алерт кладемо РУКАМИ,
    # а шлюз лишаємо в робочому стані — і ліхтар на `faulty` доводить, що прохід
    # його справді підхопив (без нього «нічого не змінилось» знову означало б
    # «нічого й не бігло»). Спіймано груповою підлогою покриття, не сюїтою.
    it "ту саму Королеву НЕ дублює — гард ПРОХОДИТЬСЯ, а не обходиться" do
      gateway = silent_gateway
      create(:ews_alert, cluster: cluster, severity: :critical,
                         alert_type: :queen_offline, status: :active,
                         message_key: "queen_silent", message_params: { uid: gateway.uid })

      expect { sweep }.not_to change { EwsAlert.alert_type_queen_offline.count }
      expect(gateway.reload.state).to eq("faulty") # ліхтар: шлюз БУВ у скоупі
    end

    # 🔴 Доти закрита тривога не піднімалась більше ніколи: свіп судив перехід, а шлюз уже був `faulty`. Крок 1
    # власного протоколу («підтвердити й закрити») знімав єдиний рядок, що ділянка сліпа.
    describe "тривогу закрито, а Королева далі мовчить" do
      let(:offline_alerts) { EwsAlert.alert_type_queen_offline }

      def close_the_alert = offline_alerts.sole.resolve!(user: create(:user, :forester))

      it "нагадує, щойно минула доба, — критичним рядком із власним ключем" do
        gateway = silent_gateway
        sweep
        close_the_alert

        travel(25.hours) do
          expect { described_class.new.perform }.to change { offline_alerts.unresolved.count }.by(1)
        end

        reminder = offline_alerts.unresolved.sole
        expect(reminder).to have_attributes(severity: "critical", cluster_id: cluster.id,
                                            message_key: "queen_still_silent")
        expect(reminder.message).to include(gateway.uid, "26 h")
      end

      it "протягом доби мовчить — інакше лист ішов би за пʼять хвилин після кожного закриття" do
        silent_gateway
        sweep
        close_the_alert

        travel(23.hours) do
          expect { described_class.new.perform }.not_to change(offline_alerts, :count)
        end
      end

      # Друге нагадування — теж за добу від закриття попереднього, а не щопроходу.
      it "активне нагадування не плодить другого" do
        silent_gateway
        sweep
        close_the_alert

        travel(25.hours) do
          described_class.new.perform
          expect { described_class.new.perform }.not_to change(offline_alerts, :count)
        end
      end

      it "переходом нагадування не лічиться" do
        silent_gateway
        sweep
        close_the_alert
        allow(SilkenNet::Metrics::GATEWAYS_OFFLINE_TOTAL).to receive(:increment)

        travel(25.hours) { described_class.new.perform }

        expect(offline_alerts.count).to eq(2) # ліхтар: нагадування справді було
        expect(SilkenNet::Metrics::GATEWAYS_OFFLINE_TOTAL).not_to have_received(:increment).with(labels: anything)
      end
    end

    # Пауза — лише для нагадування: повернення годину тому про НОВУ мовчанку не каже нічого.
    it "нова мовчанка дістає тривогу одразу, хоч попередню закрито щойно" do
      gateway = silent_gateway
      create(:ews_alert, cluster: cluster, tree: nil, severity: :critical, alert_type: :queen_offline,
                         message_key: "queen_silent", message_params: { uid: gateway.uid },
                         status: :resolved, resolved_at: 1.hour.ago)

      expect { sweep }.to change { EwsAlert.unresolved.alert_type_queen_offline.count }.by(1)
      expect(EwsAlert.unresolved.alert_type_queen_offline.sole.message_key).to eq("queen_silent")
    end

    # Те саме, коли попередню закрила ЛЮДИНА, а Королева після того озивалась: про нинішню мовчанку ще не казав ніхто.
    it "нова мовчанка — не нагадування, хоч попередню тривогу людина закрила пів години тому" do
      gateway = silent_gateway
      create(:ews_alert, cluster: cluster, tree: nil, severity: :critical, alert_type: :queen_offline,
                         message_key: "queen_silent", message_params: { uid: gateway.uid }, created_at: 5.hours.ago,
                         status: :resolved, resolved_at: 30.minutes.ago, resolver: create(:user, :forester))

      sweep

      expect(EwsAlert.unresolved.alert_type_queen_offline.sole.message_key).to eq("queen_silent")
    end

    it "faulty-шлюз без жодної тривоги дістає її тим самим проходом — першою, не нагадуванням" do
      silent_gateway(state: :faulty)

      sweep

      expect(EwsAlert.unresolved.alert_type_queen_offline.sole.message_key).to eq("queen_silent")
    end

    # Пачка `find_each` старіша за прохід: батч другої Королеви лягає, доки пишеться тривога про першу.
    it "Королева, чий батч доїхав посеред проходу, листа «мовчить» не дістає" do
      silent = silent_gateway
      heard  = silent_gateway
      allow(EwsAlert).to receive(:create!).and_wrap_original do |original, **attributes|
        Gateway.find(heard.id).heard!
        original.call(**attributes)
      end

      sweep

      expect(heard.reload.state).to eq("active")
      expect(EwsAlert.alert_type_queen_offline.sole.message_params["uid"]).to eq(silent.uid)
    end

    it "Королева, яку посеред проходу взяли на обслуговування, листа не дістає" do
      silent_gateway
      serviced = silent_gateway
      allow(EwsAlert).to receive(:create!).and_wrap_original do |original, **attributes|
        Gateway.find(serviced.id).update!(state: :maintenance)
        original.call(**attributes)
      end

      sweep

      expect(serviced.reload.state).to eq("maintenance")
      expect(EwsAlert.alert_type_queen_offline.count).to eq(1)
    end

    # Переїзд забуває голос, тож судити нема від чого, — а міряти «скільки мовчить» від порожньої мітки обірвало б прохід.
    it "Королева, яку посеред проходу перевели в інший кластер, листа не дістає, а прохід іде далі" do
      silent_gateway
      moved = silent_gateway
      allow(EwsAlert).to receive(:create!).and_wrap_original do |original, **attributes|
        Gateway.find(moved.id).update!(cluster: create(:cluster))
        original.call(**attributes)
      end

      sweep

      expect(moved.reload).to have_attributes(state: "active", last_seen_at: nil)
      expect(EwsAlert.alert_type_queen_offline.count).to eq(1)
    end

    # 🔴 На звʼязку, а доказу немає: «мовчить, кластер без uplink» гнало б людину до лісу, коли лагодити треба ключ.
    describe "приходить по накази, а жоден її батч не проходить перевірки" do
      let(:open_keys) { -> { EwsAlert.unresolved.alert_type_queen_offline.pluck(:message_key) } }

      def unproven_gateway = silent_gateway.tap { |gateway| gateway.update!(last_poll_at: 5.minutes.ago) }

      it "тривога каже саме це, з часом останнього poll-а" do
        gateway = unproven_gateway

        sweep

        alert = EwsAlert.alert_type_queen_offline.sole
        expect(alert.message_key).to eq("queen_unproven")
        expect(alert.message_params).to include("uid" => gateway.uid, "last_poll_at" => gateway.last_poll_at.utc.iso8601)
        expect(gateway.reload.state).to eq("faulty")
      end

      it "нагадування — з власним ключем" do
        gateway = unproven_gateway
        sweep
        EwsAlert.alert_type_queen_offline.sole.resolve!(user: create(:user, :forester))

        travel(25.hours) do
          gateway.update_columns(last_poll_at: 5.minutes.ago)
          described_class.new.perform
        end

        expect(open_keys.call).to eq([ "queen_still_unproven" ])
      end

      # 🔴 Саме тут спільний дедуп мовчав би: тривога «без підпису» стоїть, а Королеву тим часом украли.
      it "щойно вщухли й poll-и, «мовчить» іде тим самим проходом, хоч перша тривога ще відкрита" do
        gateway = unproven_gateway
        sweep
        gateway.update_columns(last_poll_at: (Gateway::LIVENESS_WINDOW_S + 60).seconds.ago)

        described_class.new.perform

        expect(open_keys.call).to contain_exactly("queen_unproven", "queen_silent")
      end

      it "повернення закриває обидві" do
        gateway = unproven_gateway
        sweep
        gateway.update_columns(last_poll_at: nil)
        described_class.new.perform

        gateway.reload.heard!

        expect(open_keys.call).to be_empty
      end

      # Останній poll мертвої Королеви на секунди новіший за її останній батч — живою це її не робить.
      it "щойно померлу «на звʼязку» не називає" do
        gateway = silent_gateway(silent_for: (Gateway::LIVENESS_WINDOW_S + 10).seconds)
        gateway.update!(last_poll_at: (Gateway::LIVENESS_WINDOW_S - 20).seconds.ago)

        sweep

        expect(open_keys.call).to eq([ "queen_silent" ])
      end
    end

    # 🔴 База лежала, а демон далі підтверджував батчі: вони чекають у наборі повторів, мітка живості стоїть, і перший
    # прохід після її повернення читав власну відмову як мовчанку флоту.
    describe "мовчить наша база, а не Королева" do
      after { Sidekiq::RetrySet.new.clear }

      def batch_awaiting_retry(uid, error_class: "ActiveRecord::ConnectionNotEstablished", received_at: 10.minutes.ago)
        Sidekiq::RetrySet.new.schedule(5.minutes.from_now, {
          "class" => "UnpackTelemetryWorker", "jid" => SecureRandom.hex(12), "error_class" => error_class,
          "args" => [ "AAAA", "10.0.0.1", uid, received_at.iso8601(6) ]
        })
      end

      it "Королеву, чий свіжий батч чекає повтору через базу, не судить, а сусідку без батча — судить" do
        waiting = silent_gateway
        silent  = silent_gateway
        batch_awaiting_retry(waiting.uid.downcase) # UID — такий, яким його приніс CoAP

        sweep

        expect(waiting.reload.state).to eq("active")
        expect(silent.reload.state).to eq("faulty")
        expect(EwsAlert.alert_type_queen_offline.sole.message_params["uid"]).to eq(silent.uid)
      end

      it "бере обидва імені недоступної бази: не підʼєднатись і втратити зʼєднання посеред запиту" do
        gateway = silent_gateway
        batch_awaiting_retry(gateway.uid, error_class: "ActiveRecord::ConnectionFailed")

        expect { sweep }.not_to change { gateway.reload.state }
      end

      # ⛔ Весь набір тут узяти не можна: один битий батч осліпив би сторожа на весь строк повторів.
      it "битий батч сторожа не сліпить" do
        gateway = silent_gateway
        batch_awaiting_retry(gateway.uid, error_class: "ArgumentError")

        expect { sweep }.to change { gateway.reload.state }.to("faulty")
      end

      it "батч, прийнятий раніше за вікно живості, про «зараз» не каже нічого" do
        gateway = silent_gateway
        batch_awaiting_retry(gateway.uid, received_at: (Gateway::LIVENESS_WINDOW_S + 60).seconds.ago)

        expect { sweep }.to change { gateway.reload.state }.to("faulty")
      end

      it "набору не читає, доки судити нема кого" do
        create(:gateway, cluster: cluster, state: :active, last_seen_at: 1.minute.ago)
        allow(Sidekiq::RetrySet).to receive(:new).and_call_original

        sweep

        expect(Sidekiq::RetrySet).not_to have_received(:new)
      end

      # `fail!` незворотний, а наказ людини вдруге ніхто не подасть.
      it "наказів до такої Королеви не гасить" do
        gateway = create(:gateway, cluster: cluster, state: :idle, last_seen_at: 1.minute.ago)
        command = create(:actuator_command, status: :issued, actuator: create(:actuator, gateway: gateway))
        gateway.update_columns(state: Gateway.states[:faulty], last_seen_at: 3.hours.ago)
        batch_awaiting_retry(gateway.uid)

        expect { sweep }.not_to change { command.reload.status }
      end
    end

    # Про ту саму ділянку вже сказав Helium-SOS — друга критична поруч нічого не додає.
    it "активний queen_uplink_lost нагадування не потребує" do
      gateway = silent_gateway(state: :faulty)
      create(:ews_alert, cluster: cluster, tree: nil, severity: :critical, alert_type: :queen_uplink_lost,
                         message_key: "queen_uplink_lost", message_params: { uid: gateway.uid })

      expect { sweep }.not_to change { EwsAlert.alert_type_queen_offline.count }
    end

    # Перехід і тривога — одна транзакція: `faulty` без рядка означав би, що про мовчанку не дізнався ніхто.
    # Друга Королева в тому ж проході — ліхтар, що збій першої решти не зупиняє.
    it "збій запису тривоги лишає шлюз у робочому стані, а решту проходить" do
      failing = silent_gateway
      passing = silent_gateway
      allow(EwsAlert).to receive(:create!).and_wrap_original do |original, *args, **attributes|
        raise ActiveRecord::StatementInvalid, "disk full" if attributes.dig(:message_params, :uid) == failing.uid

        original.call(*args, **attributes)
      end

      sweep

      expect(failing.reload.state).to eq("active")
      expect(passing.reload.state).to eq("faulty")
      expect(EwsAlert.unresolved.alert_type_queen_offline.sole.message_params["uid"]).to eq(passing.uid)
    end

    it "пропускає maintenance (людина вже знає)" do
      gateway = silent_gateway(state: :maintenance)
      expect { sweep }.not_to change { gateway.reload.state }
    end

    it "пропускає ніколи-не-бачених (last_seen_at nil — ще не народжений в ефірі)" do
      gateway = create(:gateway, cluster: cluster, state: :idle, last_seen_at: nil)
      expect { sweep }.not_to change { gateway.reload.state }
      expect(EwsAlert.alert_type_queen_offline.count).to eq(0)
    end

    it "не чіпає шлюз у межах sleep-інтервалу з люфтом" do
      gateway = create(:gateway, cluster: cluster, state: :active,
                                 config_sleep_interval_s: 3600,
                                 last_seen_at: (Gateway::LIVENESS_WINDOW_S - 300).seconds.ago)
      expect { sweep }.not_to change { gateway.reload.state }
    end
  end

  describe "повернення в ефір" do
    it "recover'ить faulty-шлюз і резолвить queen_offline-алерт" do
      gateway = silent_gateway
      sweep
      alert = EwsAlert.alert_type_queen_offline.last

      gateway.reload.mark_seen! # свіжий last_seen_at → online
      expect { described_class.new.perform }
        .to change { gateway.reload.state }.from("faulty").to("idle")
      expect(alert.reload.status_resolved?).to be(true)
      expect(alert.resolution_log.last["key"]).to eq("gateway_returned")
      expect(alert.resolution_texts.join).to include(gateway.uid)
    end

    # 🔴 Батч і poll ідуть одним сеансом, секундами один по одному, тож свіп між ними майже не встигає. Доти hint
    # переводив `faulty` прямо в `updating`, і повернення не бачив ніхто: рядок «мовчить» про живу Королеву стояв
    # далі, а кластер лічився темним. Ланцюг тут увесь: кампанія → тиша → свіп → батч і poll → свіп → наступний poll.
    it "закриває queen_offline і тоді, коли Королева повернулась посеред OTA-кампанії" do
      firmware = create(:bio_contract_firmware, bytecode_payload: "AB" * 64)
      gateway = silent_gateway(state: :updating)
      create(:hardware_key, device_uid: gateway.uid)
      gateway.update!(pending_firmware_id: firmware.id, ota_started_at: 2.hours.ago)
      Ota::PackageStore.warm!(firmware, cluster.id)
      sweep
      alert = EwsAlert.alert_type_queen_offline.sole

      gateway.reload.mark_seen!
      Downlink::PendingQueueService.poll_reply(gateway: gateway, query: { "fw" => "0" })
      described_class.new.perform

      expect(alert.reload.status).to eq("resolved")
      expect(gateway.reload).to have_attributes(state: "idle", pending_firmware_id: firmware.id)

      Downlink::PendingQueueService.poll_reply(gateway: gateway, query: { "fw" => "0" })
      expect(gateway.reload.state).to eq("updating")
    end

    # Кінець мовчанки, яку людина закрила раніше, знає лише повернення: глушник тиші дерев рахує поріг від нього.
    it "на тривозі, закритій людиною, повернення дописує свій час — один раз" do
      gateway = silent_gateway
      sweep
      alert = EwsAlert.alert_type_queen_offline.sole
      alert.resolve!(user: create(:user, :forester))

      gateway.reload.heard!
      first_return = gateway.last_seen_at.utc.iso8601
      expect(alert.reload.message_params["returned_at"]).to eq(first_return)

      gateway.update_columns(state: Gateway.states[:faulty], last_seen_at: 10.minutes.from_now)
      described_class.new.perform

      expect(gateway.reload.state).to eq("idle") # ліхтар: друге повернення було
      expect(alert.reload.message_params["returned_at"]).to eq(first_return)
    end

    # Дзеркало пари «перехід + тривога»: стан і рядок про одну мовчанку знімаються разом, тож збій лишає обидва.
    it "збій закриття тривоги лишає шлюз faulty — наступний прохід дотисне обидва" do
      gateway = silent_gateway
      sweep
      gateway.reload.mark_seen!
      allow_any_instance_of(EwsAlert).to receive(:resolve!).and_raise(ActiveRecord::StatementInvalid, "disk full")

      described_class.new.perform

      expect(gateway.reload.state).to eq("faulty")
    end

    # Обслуговування — стан, поставлений людиною, а «мовчить» — рядок про ефір: спростовує його лише ефір, за
    # будь-якого стану. Доти рядок стояв над живою Королевою, доки його не закриє людина.
    describe "шлюз тим часом узяли на обслуговування" do
      let(:gateway) { silent_gateway }
      let(:alert) { EwsAlert.alert_type_queen_offline.sole }

      before do
        gateway
        sweep
        gateway.reload.enter_maintenance!
      end

      it "озвався — тривогу закрито, а стан лишається людині" do
        gateway.mark_seen!

        described_class.new.perform

        expect(alert).to have_attributes(status: "resolved", resolved_by: nil)
        expect(gateway.reload.state).to eq("maintenance")
      end

      it "озвався вже в строю — теж" do
        gateway.exit_maintenance!
        gateway.mark_seen!

        described_class.new.perform

        expect(alert.status).to eq("resolved")
        expect(gateway.reload.state).to eq("idle")
      end

      it "далі мовчить — тривога стоїть" do
        described_class.new.perform

        expect(alert.status).to eq("active")
      end

      # Однаковий `uid` в іншому кластері — не той рядок, що закриває її повернення, і щопроходу «повертати» її нема чого.
      it "тривогу з іншого кластера повернення не чіпає" do
        alert.update!(cluster: create(:cluster))
        gateway.exit_maintenance!
        gateway.mark_seen!

        expect(Gateway.online.declared_silent).to be_empty
        described_class.new.perform

        expect(alert.status).to eq("active")
      end
    end

    # [ARCH.34] Helium-SOS-алерт не мав резолвера ЖОДНОГО: HeliumSosWorker обіцяв
    # «sweeper-recovery після повернення батчів», але sweeper фільтрував лише
    # queen_offline → рядок лишався активним вічно й латчив comms_no_ack? назавжди.
    it "резолвить і queen_uplink_lost (Helium-SOS), не лише queen_offline" do
      gateway = silent_gateway
      # ⚠️ `uid` у фікстурі несучий: резолвер скоупиться парою cluster+uid
      # [ARCH.54], а живий писач (`HeliumSosWorker#create_sos_alert`) кладе його
      # від народження — фікстура без нього описувала б рядок, якого продюсер не
      # створює.
      sos = create(:ews_alert, cluster: cluster, severity: :critical,
                               alert_type: :queen_uplink_lost, status: :active,
                               message_params: { uid: gateway.uid })
      sweep

      gateway.reload.mark_seen! # свіжий last_seen_at → online
      described_class.new.perform

      expect(sos.reload.status_resolved?).to be(true)
    end

    # 🔴 [ARCH.54] Дзеркальна половина фіксу, і без неї він створив би НОВИЙ дефект,
    # гірший за початковий: сигнал не глушився б при народженні, а гасився б чужою
    # подією вже після того, як його побачила людина.
    it "повернення однієї Королеви НЕ резолвить алерт іншої, що досі faulty" do
      returning = silent_gateway
      staying   = silent_gateway
      sweep # обидві faulty, обидві мають власний queen_offline

      alert_of_staying = EwsAlert.alert_type_queen_offline
                                 .find { |a| a.message_params["uid"] == staying.uid }
      expect(alert_of_staying).to be_present # ліхтар: пін нижче не на порожнечі

      returning.reload.mark_seen! # у ефірі лише вона
      described_class.new.perform

      expect(alert_of_staying.reload.status_active?).to be(true)
      expect(EwsAlert.alert_type_queen_offline
                     .find { |a| a.message_params["uid"] == returning.uid }
                     .status_resolved?).to be(true)
    end

    # [SLASH-1 gap-E] Дискримінатор «машина vs людина» тримається на ДЕФОЛТНОМУ kwarg'у
    # resolve!(user: nil) — майбутній машинний resolve-сайт, що передасть system-user,
    # мовчки стер би різницю «закрила машина ⊥ закрила людина» (gap-E). Піна, щоб
    # ламалось ГУЧНО, тут.
    it "лишає resolved_by NULL — машинний resolve мусить лишатись відрізнимим (gap-E)" do
      gateway = silent_gateway
      sweep
      alert = EwsAlert.alert_type_queen_offline.last

      gateway.reload.mark_seen!
      described_class.new.perform

      expect(alert.reload.resolved_by).to be_nil
    end
  end

  describe "метрики" do
    it "лічить перехід і attest-lapse" do
      silent_gateway
      allow(SilkenNet::Metrics::GATEWAYS_OFFLINE_TOTAL).to receive(:increment)
      allow(SilkenNet::Metrics::GATEWAY_ATTEST_LAPSED).to receive(:set).with(0)

      sweep

      expect(SilkenNet::Metrics::GATEWAYS_OFFLINE_TOTAL).to have_received(:increment).with(labels: { cluster_id: cluster.id.to_s })
      expect(SilkenNet::Metrics::GATEWAY_ATTEST_LAPSED).to have_received(:set).with(0)
    end

    # P0 «кластер осліп» судить кожен кластер окремо. Одне число на флот тримала б запаленим перша ж замінена Королева —
    # списання для шлюзу немає (ARCH.76), — і наступна справжня смерть міняла б число, а не стан правила.
    describe "ґейдж сліпих кластерів" do
      # `fetch`, не `get`: той віддає нуль і за ряд, якого немає.
      def blind(cluster) = SilkenNet::Metrics::GATEWAYS_FAULTY.values.fetch({ cluster_id: cluster.id.to_s })

      it "замінена Королева поруч із живою мовчить, а кластер без жодної дістає власний ряд" do
        silent_gateway
        create(:gateway, cluster: cluster, last_seen_at: 1.minute.ago)
        sweep
        expect(blind(cluster)).to eq(0)

        elsewhere = create(:cluster)
        2.times { create(:gateway, cluster: elsewhere, state: :active, last_seen_at: 3.hours.ago) }
        described_class.new.perform

        expect([ blind(cluster), blind(elsewhere) ]).to eq([ 0, 2 ])
      end

      it "гасне, щойно Королева повернулась, і тоді, коли шлюзів у кластері вже немає" do
        returning = silent_gateway
        gone = create(:gateway, cluster: create(:cluster), state: :active, last_seen_at: 3.hours.ago)
        sweep
        expect([ blind(cluster), blind(gone.cluster) ]).to eq([ 1, 1 ])

        returning.reload.mark_seen!
        emptied = gone.cluster
        gone.reload.update!(cluster: cluster, state: :maintenance)
        described_class.new.perform

        expect([ blind(cluster), blind(emptied) ]).to eq([ 0, 0 ])
      end
    end

    # [INF.17] Батчі доходять, а по накази Королева не приходить: сирени, часу й OTA вона не дістане, хоч екран і
    # аварійний протокол вважають її досяжною. Так виглядає й демон, що приймає батчі (досить Redis), а на poll-ах падає.
    describe "ґейдж Королев, яких чути, а poll-ів від них немає" do
      def unserved(cluster) = SilkenNet::Metrics::GATEWAYS_NOT_POLLING.values.fetch({ cluster_id: cluster.id.to_s })

      it "лічить ту, чий poll старший за вікно живості, і ту, що не поллила ніколи, — доки не прийдуть" do
        overdue = create(:gateway, cluster: cluster, last_seen_at: 1.minute.ago, last_poll_at: (Gateway::LIVENESS_WINDOW_S + 60).seconds.ago)
        never = create(:gateway, cluster: cluster, last_seen_at: 1.minute.ago, last_poll_at: nil)
        sweep
        expect(unserved(cluster)).to eq(2)

        [ overdue, never ].each { |gateway| gateway.update!(last_poll_at: 1.minute.ago) }
        described_class.new.perform
        expect(unserved(cluster)).to eq(0)
      end

      it "мовчить про ту, якої не чути, — її тишу каже P0" do
        silent_gateway
        sweep

        expect(unserved(cluster)).to eq(0)
      end

      # Poll прошивка не повторює: одна спроба на флаш. Тож один загублений — звичайний ефір, а два поспіль — уже ні.
      it "правило чекає довше, ніж триває один загублений poll, і коротше, ніж два" do
        rule = YAML.safe_load(Rails.root.join("deploy/grafana/alerts/silkennet-alerts.yaml").read, aliases: true)
                   .fetch("groups").flat_map { |group| group.fetch("rules") }.find { |r| r["uid"] == "sn-alert-gateway-not-polling" }
        between_polls = Downlink::PendingQueueService::WORST_CASE_POLL_INTERVAL_S + Downlink::PendingQueueService::FLUSH_SESSION_BUDGET_S
        # Скільки секунд poll прострочений; ґейдж запалює й гасить його прохід свіпу, тож кожен край рухомий на період крону.
        overdue_for = ->(lost) { ((lost + 1) * between_polls) - Gateway::LIVENESS_WINDOW_S }
        sweep_period = 5.minutes.to_i

        expect(rule.fetch("for")).to match(/\A\d+h\z/)
        expect(rule.fetch("for").to_i.hours.to_i).to be_between(overdue_for[1] + sweep_period, overdue_for[2] - sweep_period)
      end
    end

    # Правило й лічильник, який воно читає, — дві половини одного твердження: окрема Королева не дає більше за один
    # перехід на вікно живості, тож вужче вікно правила не спрацювало б на ній ніколи.
    describe "правило sn-alert-gateway-flapping" do
      include FleetClock

      let(:rule) do
        YAML.safe_load(Rails.root.join("deploy/grafana/alerts/silkennet-alerts.yaml").read, aliases: true)
            .fetch("groups").flat_map { |group| group.fetch("rules") }.find { |rule| rule["uid"] == "sn-alert-gateway-flapping" }
      end
      let(:models) { rule.fetch("data").map { |datum| datum.fetch("model") } }
      let(:expr) { models.filter_map { |model| model["expr"] }.sole }
      let(:threshold) { models.filter_map { |model| model.dig("conditions", 0, "evaluator", "params", 0) }.sole }
      let(:window) { expr[/\[(\d+)[mh]\]/, 1].to_i.public_send(expr[/\[\d+m\]/] ? :minutes : :hours) }

      # Найбільший приріст серед рядів, як його бачить `sum by (…)` правила: мітки, яких вираз не називає, злито.
      def worst_increase
        grouped = -> { SilkenNet::Metrics::GATEWAYS_OFFLINE_TOTAL.values.each_with_object(Hash.new(0)) { |(labels, value), sums| sums[labels.slice(*kept_labels)] += value } }
        before = grouped.call
        yield
        grouped.call.map { |labels, value| value - before[labels] }.max.to_i
      end

      def kept_labels = expr[/by \(([^)]+)\)/, 1].split(", ").map(&:to_sym)

      it "говорить про Королеву, що озивається раз на дві години" do
        gateway = create(:gateway, cluster: cluster, state: :active, last_seen_at: Time.current)

        flickering = worst_increase do
          (window / 2.hours).to_i.times do
            time_passes(80.minutes)
            described_class.new.perform
            time_passes(40.minutes)
            gateway.reload.heard!
          end
        end

        expect(flickering).to be > threshold
      end

      # `increase()` дотягує приріст до країв вікна, тож два переходи читає як 2,00x: поріг «понад два» палав би вже на
      # них, а текст правила обіцяє три.
      it "мовчить про два обриви за вікно" do
        two_transitions = 2 * window.to_f / (window - 2 * 15.seconds).to_f # скрейп кожні 15 с (`deploy/alloy/config.alloy`)

        expect(two_transitions).to be_between(2.0001, threshold)
      end

      it "мовчить про три різні Королеви, що замовкли за одну пів години" do
        3.times { create(:gateway, cluster: create(:cluster), state: :active, last_seen_at: 3.hours.ago) }

        expect(worst_increase { sweep }).to be_between(1, threshold)
      end

      # Мітки `uid` бюджет серій не дає, тож спільний збій каналу росте так само, як мерехтіння: розвести їх може лише
      # людина, за UID, — і опис мусить їй про це сказати.
      it "говорить і про три Королеви ОДНОГО кластера, що замовкли по разу, — і опис їх мерехтінням не зве" do
        3.times { silent_gateway }

        expect(worst_increase { sweep }).to be > threshold
        expect(rule.dig("annotations", "description")).to include("РІЗНІ UID по разу", "спільний збій")
      end
    end
  end

  describe "attest-lapse (QATT-Королева без свіжого підпису)" do
    it "рахує online-шлюз з pubkey і простроченим last_attested_at" do
      gateway = create(:gateway, cluster: cluster, state: :active,
                                 config_sleep_interval_s: 3600,
                                 last_seen_at: 1.minute.ago,
                                 last_attested_at: 2.days.ago)
      create(:hardware_key, device_uid: gateway.uid,
                            ed25519_public_key_hex: "a" * 64)

      allow(SilkenNet::Metrics::GATEWAY_ATTEST_LAPSED).to receive(:set).with(1)
      allow(SilkenNet::Metrics::GATEWAYS_FAULTY).to receive(:set)

      sweep

      expect(SilkenNet::Metrics::GATEWAY_ATTEST_LAPSED).to have_received(:set).with(1)
    end

    it "рахує QATT-шлюз, що НІКОЛИ не атестувався (attested nil при pubkey)" do
      gateway = create(:gateway, cluster: cluster, state: :active,
                                 config_sleep_interval_s: 3600,
                                 last_seen_at: 1.minute.ago, last_attested_at: nil)
      create(:hardware_key, device_uid: gateway.uid,
                            ed25519_public_key_hex: "b" * 64)

      allow(SilkenNet::Metrics::GATEWAY_ATTEST_LAPSED).to receive(:set).with(1)
      allow(SilkenNet::Metrics::GATEWAYS_FAULTY).to receive(:set)

      sweep

      expect(SilkenNet::Metrics::GATEWAY_ATTEST_LAPSED).to have_received(:set).with(1)
    end

    it "не рахує L0-шлюз без pubkey" do
      create(:gateway, cluster: cluster, state: :active,
                       config_sleep_interval_s: 3600,
                       last_seen_at: 1.minute.ago, last_attested_at: nil)

      allow(SilkenNet::Metrics::GATEWAY_ATTEST_LAPSED).to receive(:set).with(0)
      allow(SilkenNet::Metrics::GATEWAYS_FAULTY).to receive(:set)

      sweep

      expect(SilkenNet::Metrics::GATEWAY_ATTEST_LAPSED).to have_received(:set).with(0)
    end
  end

  # [ARCH.59] Королева, що залипла в :updating. ⚠️ Шлюзи тут навмисно ONLINE
  # (`last_seen_at: 1.minute.ago`) — саме в цьому й дефект: `flag_silent_gateways`
  # вимагає `Gateway.offline`, тож stuck-OTA на живій Королеві був невидимий
  # НАЗАВЖДИ, і жоден інший прохід його не бачив.
  describe "залипла OTA-кампанія" do
    def updating_gateway(started_ago:, sleep_s: 3600, firmware_id: 77)
      create(:gateway, cluster: cluster, state: :updating,
                       config_sleep_interval_s: sleep_s,
                       last_seen_at: 1.minute.ago,
                       pending_firmware_id: firmware_id,
                       ota_started_at: started_ago&.ago)
    end

    it "звільняє шлюз, знімає кампанію і лишає версію прошивки незмінною" do
      gateway = updating_gateway(started_ago: 30.hours)
      version_before = gateway.firmware_version

      expect { sweep }.to change { gateway.reload.state }.from("updating").to("idle")

      expect(gateway.pending_firmware_id).to be_nil
      expect(gateway.ota_started_at).to be_nil
      # 🔴 Несуче: `idle` не сміє стверджувати УСПІХ оновлення.
      expect(gateway.firmware_version).to eq(version_before)
    end

    it "залишає слід алертом, який називає кампанію" do
      updating_gateway(started_ago: 30.hours, firmware_id: 42)

      expect { sweep }.to change { EwsAlert.where(message_key: "queen_ota_stuck").count }.by(1)

      alert = EwsAlert.find_by(message_key: "queen_ota_stuck")
      expect(alert.severity).to eq("medium")
      expect(alert.message_params["firmware_id"]).to eq(42)
    end

    # Версію шлюзу могло вже стерти повернення після ребуту [FW.68], а частина дерев — устигнути зібрати новий контракт,
    # тож «версія лишилась старою» була б неправдою. Правдиве завжди одне: хто саме лишився на попередньому.
    it "тривога каже про дерева, що контракту не зібрали, — кожною мовою" do
      updating_gateway(started_ago: 30.hours)
      sweep
      alert = EwsAlert.find_by(message_key: "queen_ota_stuck")

      silent = I18n.available_locales.reject do |locale|
        I18n.with_locale(locale) { alert.message.include?(I18n.t("navigation.breadcrumb.segments.trees").downcase) }
      end
      expect(silent).to be_empty
    end

    # Дедуп по `uid`: друга залипла кампанія того самого шлюза, поки перший алерт не розвʼязано
    # людиною, звільняє шлюз, але другого `queen_ota_stuck` не плодить. ⊕ [DOC-T.131 · W1] Пін
    # куплено підлогою гілкового покриття Workers: зріз мінт-воркерів схуд знаменник групи, і ця
    # досяжна гілка (`return if ota_stuck_alert_exists?`) — та, якої бракувало (скіл `backend` #76:
    # пін на досяжну гілку, не ратчет). Мутант без рядка дає другий алерт.
    it "не плодить другий алерт на повторне залипання, поки перший не розвʼязано" do
      gateway = updating_gateway(started_ago: 30.hours, firmware_id: 42)
      sweep
      gateway.update!(state: :updating, pending_firmware_id: 43, ota_started_at: 30.hours.ago)

      expect { described_class.new.perform }
        .not_to(change { EwsAlert.where(message_key: "queen_ota_stuck").count })
      expect(gateway.reload.state).to eq("idle")
    end

    # [SEC.20] Зняття мусить дійти й до відкритої сторінки: без цього бар лишався
    # на TRANSMITTING, а FAILED діставав лише від мертвого push-воркера.
    it "шле FAILED на прогрес-бар шлюза після зняття кампанії" do
      gateway = updating_gateway(started_ago: 30.hours)
      allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to).and_call_original

      sweep

      expect(Turbo::StreamsChannel).to have_received(:broadcast_replace_to)
        .with(TurboStreams::Name.gateway_ota(gateway),
              hash_including(target: Firmwares::OtaProgressBar.dom_id(gateway.uid),
                             html: a_string_including("FAILED")))
    end

    it "збій FAILED-броадкасту не обриває прохід для решти флоту" do
      first  = updating_gateway(started_ago: 30.hours)
      second = updating_gateway(started_ago: 30.hours, firmware_id: 78)
      allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to).and_call_original
      allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)
        .with(TurboStreams::Name.gateway_ota(first), any_args)
        .and_raise(StandardError, "cable down")

      sweep

      expect([ first.reload.state, second.reload.state ]).to eq(%w[idle idle])
      expect(second.pending_firmware_id).to be_nil
    end

    # 🔴 [SEC.20] Залиплу кампанію людина заміняє новою, а прохід читає флот пачкою: зняття без перечитування стирало б
    # щойно виданий наказ — і тривога казала б про кампанію, якої вже немає.
    it "не знімає кампанії, яку людина замінила, доки прохід ішов флотом" do
      first  = updating_gateway(started_ago: 30.hours)
      second = updating_gateway(started_ago: 30.hours, firmware_id: 78)
      allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to).and_call_original
      allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to).with(TurboStreams::Name.gateway_ota(first), any_args) do
        Gateway.where(id: second.id).update_all(pending_firmware_id: 79, ota_started_at: Time.current)
      end

      sweep

      expect(second.reload).to have_attributes(state: "updating", pending_firmware_id: 79, ota_started_at: be_present)
      expect(EwsAlert.where(message_key: "queen_ota_stuck").count).to eq(1)
    end

    # 🔴 Негативна половина, і без неї пін вище був би небезпечним: watchdog, що
    # не розрізняє живу кампанію, убивав би КОЖЕН OTA-деплой. Вікно виведене з
    # каденсу (4 чанки/флаш, флаш ≈ година), тож 2 години — нормальна кампанія.
    it "НЕ чіпає кампанію, що триває в межах вікна" do
      gateway = updating_gateway(started_ago: 2.hours)

      expect { sweep }.not_to(change { gateway.reload.state })
      expect(gateway.pending_firmware_id).to eq(77)
      expect(EwsAlert.where(message_key: "queen_ota_stuck")).to be_empty
    end

    # Backstop-предикат: стан без якоря. Жоден викликаний писач такого не створює
    # (`PendingQueueService` пише пару одним `update!`), а `begin_update!` із консолі
    # чи ручна правка даних можуть — і саме цей випадок sweep інакше не бачить.
    it "ловить :updating БЕЗ якоря ota_started_at" do
      gateway = updating_gateway(started_ago: nil)
      gateway.update_columns(updated_at: 30.hours.ago)

      expect { sweep }.to change { gateway.reload.state }.from("updating").to("idle")
    end

    it "не дублює алерт для тієї самої Королеви" do
      updating_gateway(started_ago: 30.hours)
      described_class.new.perform

      expect { described_class.new.perform }
        .not_to(change { EwsAlert.where(message_key: "queen_ota_stuck").count })
    end

    # [ARCH.59] Нога (3) — «затаргечений, але не анонсований»: кампанію записав
    # диспетчер, а hint не пішов ЖОДНОГО разу, тож `state` лишився робочим і
    # обидві ноги вище сліпі до нього ЗА ПОБУДОВОЮ (обидві вимагають
    # `:updating`). Сюди однаково сходяться шлюз без `hardware_key`, Королева,
    # що не поллить, і dangling `pending_firmware_id`.
    def targeted_gateway(dispatched_ago:, firmware_id: 91)
      create(:gateway, cluster: cluster, state: :idle,
                       last_seen_at: 1.minute.ago,
                       pending_firmware_id: firmware_id,
                       ota_started_at: dispatched_ago.ago)
    end

    it "ловить затаргечений шлюз, якому hint не пішов ЖОДНОГО разу" do
      gateway = targeted_gateway(dispatched_ago: 30.hours)

      expect { sweep }.to change { gateway.reload.pending_firmware_id }.from(91).to(nil)

      # 🔴 Стан НЕ чіпається: `finish_update!` тут кинув би InvalidTransition,
      # rescue проковтнув би його — і кампанія лишилась би висіти, а прохід
      # рахувався б виконаним.
      expect(gateway.state).to eq("idle")
      expect(gateway.ota_started_at).to be_nil
      expect(EwsAlert.where(message_key: "queen_ota_stuck").count).to eq(1)
    end

    # 🔴 Дзеркало, без якого нога (3) убивала б КОЖНУ щойно націлену кампанію:
    # між диспатчем і першим poll'ом шлюз штатно стоїть рівно в цьому стані.
    it "НЕ чіпає щойно націлену кампанію, яку ще не встигли анонсувати" do
      gateway = targeted_gateway(dispatched_ago: 2.hours)

      expect { sweep }.not_to(change { gateway.reload.pending_firmware_id })
      expect(EwsAlert.where(message_key: "queen_ota_stuck")).to be_empty
    end
  end

  # [FW.60 · SEC.22] Писач `Ota::PackageStore` номер два: coap сам не пакує, а ту
  # саму версію вдруге не задиспатчиш (hiwater → «rollback»), тож витіснення кешу
  # без цього кроку ховало б живу кампанію назавжди.
  describe "прогрів OTA-пакунків живої кампанії [FW.60]" do
    let(:firmware) { create(:bio_contract_firmware, bytecode_payload: "AB" * 64) }

    before do
      Rails.cache.clear
      create(:gateway, cluster: cluster, last_seen_at: 1.minute.ago,
                       pending_firmware_id: firmware.id, ota_started_at: 1.minute.ago)
    end

    it "пакує кампанію, чиї пакунки кеш втратив" do
      sweep

      expect(Ota::PackageStore.read(firmware.id, cluster.id)).to be_present
    end

    it "не перепаковує прогріту" do
      Ota::PackageStore.warm!(firmware, cluster.id)
      allow(OtaPackagerService).to receive(:prepare).and_call_original

      sweep

      expect(OtaPackagerService).not_to have_received(:prepare)
    end

    it "одна непакована прошивка не лишає холодними решту" do
      broken = create(:bio_contract_firmware, bytecode_payload: "AB" * 64)
      create(:gateway, cluster: create(:cluster), last_seen_at: 1.minute.ago,
                       pending_firmware_id: broken.id, ota_started_at: 1.minute.ago)
      allow(OtaPackagerService).to receive(:prepare).and_wrap_original do |original, fw, **kw|
        raise ArgumentError, "bytecode is empty" if fw.id == broken.id

        original.call(fw, **kw)
      end

      expect { sweep }.not_to raise_error
      expect(Ota::PackageStore.read(firmware.id, cluster.id)).to be_present
    end
  end

# 🔴 [ARCH.75] Пʼята нога: наказ, який уже НЕМОЖЛИВО доставити, мусить діставати
# термінальний стан — і поза poll-трактом.
#
# Механізм, чому без неї він лежить вічно. Термінатор недоставного наказу жив у
# push-тракті — `sidekiq_retries_exhausted` push-воркера ставив `failed`, — а FW.60
# зняв той тракт разом із ним.
# Лишається poll-тракт, а він матеріалізує кінець лише в момент видачі — тобто
# рівно тоді, коли шлюз ПРИХОДИТЬ. На шлюзі, що не прийде більше ніколи, наказ
# лишається `pending` назавжди.
#
# 🔴 Ціна не бухгалтерська: `live_pending` тримає 409 у контролері, а наказ від
# людини не має `expires_at` ВЗАГАЛІ (писачів TTL рівно два — протокольний
# `EmergencyResponseService` і STOP safety-свіпа), тож `scope :expired` його не
# матчить ніколи. Один клік по мертвому шлюзу назавжди відрізав форестера від
# цього актуатора.
#
# ⚖️ Дискримінатор — ПОДІЯ, не час (присуд founder 2026-08-17): наказ мертвий,
# коли його шлюз оголошено `faulty`. Сигнал уже ратифікований і рахується;
# часовий поріг завів би друге непідписане число поруч із відкритим ⚖️ про
# `relevance`. Свіп по стану (а не гачок на `report_fault!`) обраний тому, що
# шляхів у `faulty` ДВА — цей воркер і `HeliumSosWorker`, — тож гачок на один
# був би N−1 із N.
describe "недоставні накази на мертвому шлюзі [ARCH.75]" do
  # ⚠️ ФІКСТУРА тут несуча, і дві перші редакції були нереальні — система сама
  # це показала. (1) Наказ можна подати лише ЖИВІЙ Королеві: `dispatch_to_edge!`
  # (after_commit on create) валить його одразу, якщо актуатор не готовий, тож
  # «створити на вже-мертвому» не буває. (2) `faulty` зі СВІЖИМ `last_seen_at`
  # нога 2 повертає в `idle` ще до цієї ноги — і це правильно. Отже єдиний
  # чесний порядок: подати наказ живій, і лише потім замовкнути.
  def command_on(gateway, status: :issued)
    create(:actuator_command, status: status, actuator: create(:actuator, gateway: gateway))
  end

  def live_gateway
    create(:gateway, cluster: cluster, state: :active,
                     config_sleep_interval_s: 60, last_seen_at: Time.current)
  end

  # Замовкання ПІСЛЯ видачі наказу; `update_columns` — щоб не смикати колбеки.
  def go_silent!(gateway)
    gateway.update_columns(last_seen_at: (Gateway::LIVENESS_WINDOW_S + 300).seconds.ago)
  end

  it "переводить у failed наказ, який уже неможливо доставити" do
    gateway = live_gateway
    command = command_on(gateway)
    go_silent!(gateway)
    gateway.report_fault! # уже мертва до початку проходу (напр. шлях HeliumSos)

    expect { sweep }.to change { command.reload.status }.from("issued").to("failed")
  end

  # Стелю актуатора знизили, доки наказ чекав: рядок не проходить власної валідації, і звичайний `fail!` щопроходу
  # кидав би виняток, лишаючи його в черзі — без кінця, без сліду й із 409 для кожного наступного наказу.
  it "гасить і наказ, довший за нинішню стелю актуатора, — зі слідом в аудиті й на екрані" do
    create(:user, :super_admin, email_address: User::ORACLE_EXECUTIONER_EMAIL)
    gateway = live_gateway
    command = command_on(gateway)
    command.actuator.update!(max_active_duration_s: command.duration_seconds - 1)
    expect(command.reload).not_to be_valid
    go_silent!(gateway)
    AuditLogWorker.jobs.clear
    allow(ActuatorCommandWorker).to receive(:broadcast_command_state_static)

    expect { sweep }.to change { command.reload.status }.from("issued").to("failed")

    expect(command.error_message).to include("Королева недосяжна")
    expect(ActuatorCommandWorker).to have_received(:broadcast_command_state_static).with(command)
    trail = AuditLogWorker.jobs.map { |job| job["args"].first }.find { |attrs| attrs["action"] == "actuator_to_failed" }
    expect(trail["metadata"]).to include("from" => "issued", "reason" => "unpersistable")
  end

  # 🔴 Половина, без якої гейт нічого не доводить: свіп, що валить УСЕ підряд,
  # проходить перший приклад так само.
  it "НЕ чіпає наказ на живому шлюзі" do
    command = command_on(live_gateway)

    expect { sweep }.not_to(change { command.reload.status })
  end

  # ⊕ [ARCH.109] `faulty` буває й без тиші: Королева, чий підпис не сходиться, живості не доводить, але щогодини приходить
  # по накази з чинним HMAC. Її черга не мертва — поки свіжа мітка poll-а.
  it "НЕ чіпає наказ Королеви, що faulty, але далі поллить, — і гасить його, щойно poll-и вщухли" do
    gateway = live_gateway
    command = command_on(gateway)
    go_silent!(gateway)
    gateway.update_columns(last_poll_at: 10.minutes.ago)

    expect { sweep }.not_to(change { command.reload.status })
    expect(gateway.reload).to be_faulty

    gateway.update_columns(last_poll_at: (Gateway::LIVENESS_WINDOW_S + 60).seconds.ago)
    expect { described_class.new.perform }.to change { command.reload.status }.from("issued").to("failed")
  end

  # `pending` = issued+sent; наказ, що вже дійшов, термінувати нема за що.
  it "НЕ чіпає наказ, який Королева вже підтвердила" do
    gateway = live_gateway
    command = command_on(gateway, status: :acknowledged)
    go_silent!(gateway)
    gateway.report_fault!

    expect { sweep }.not_to(change { command.reload.status })
  end

  # 🔴 Порядок ніг несучий: Королева, що вмирає В ЦЬОМУ Ж проході, мусить лишити
  # по собі термінований наказ тим самим проходом — інакше він живе зайвий цикл
  # крону. Тут `report_fault!` НЕ кличеться: його робить нога 1.
  it "прибирає накази Королеви, яка замовкла саме в цьому проході" do
    gateway = live_gateway
    command = command_on(gateway)
    go_silent!(gateway)

    expect { sweep }.to change { command.reload.status }.from("issued").to("failed")
    expect(gateway.reload).to be_faulty
  end
end
end
