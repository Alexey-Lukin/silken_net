# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V1::DashboardController, type: :request do
  let(:organization) { create(:organization) }
  let(:user) { create(:user, organization: organization) }
  let(:api_token) { user.generate_token_for(:api_access) }
  let(:headers) { { "Authorization" => "Bearer #{api_token}" } }

  let!(:cluster) { create(:cluster, organization: organization) }

  describe "GET /dashboard" do
    context "when as JSON" do
      it "returns dashboard stats" do
        get "/dashboard", headers: headers, as: :json
        expect(response).to have_http_status(:ok)

        body = response.parsed_body
        expect(body).to have_key("trees")
        # ⊕ [DOC-T.131 · W1] Блок `economy` (бали гаманців, намінтований SCC) знято разом із мінтом.
        expect(body).not_to have_key("economy")
        expect(body).to have_key("security")
        expect(body).to have_key("energy")
        expect(body).not_to have_key("global_onchain_carbon")
      end

      it "returns correct tree stats" do
        tree = create(:tree, cluster: cluster, status: :active)
        create(:telemetry_log, tree: tree, voltage_mv: 4200, created_at: 30.minutes.ago)

        get "/dashboard", headers: headers, as: :json
        expect(response).to have_http_status(:ok)

        trees = response.parsed_body["trees"]
        expect(trees["total"]).to be >= 1
        expect(trees["active"]).to be >= 1
      end

      it "returns security stats" do
        tree = create(:tree, cluster: cluster)
        create(:ews_alert, cluster: cluster, tree: tree, status: :active)

        get "/dashboard", headers: headers, as: :json
        expect(response).to have_http_status(:ok)

        security = response.parsed_body["security"]
        expect(security["active_alerts"]).to be >= 1
      end

      it "returns energy stats" do
        get "/dashboard", headers: headers, as: :json
        expect(response).to have_http_status(:ok)

        energy = response.parsed_body["energy"]
        expect(energy).to have_key("avg_voltage")
        # [ARCH.84/ARCH.99] Без `status`: за LDO 3.3 В шина VDDA про запас енергії
        # мовчить, крім холодного dropout, тож вердикт на ній — фабрикація.
        expect(energy).not_to have_key("status")
      end
    end

    context "when as HTML" do
      it "renders the dashboard page" do
        get "/dashboard", headers: headers
        expect(response).to have_http_status(:ok)
      end

      # [UI.5] Роле-фільтр меню живе в компоненті, а ПРОВОДКА актора — у
      # `DashboardLayout`. Компонентна спека другої половини не бачить у принципі
      # (вона конструює сайдбар повз layout), тож забутий kwarg лишив би її зеленою
      # при повністю відкритому меню. Позитивна половина обовʼязкова: без неї
      # приклад проходив би й на порожній сторінці, тобто не доводив би нічого.
      it "ховає від subscriber пункти меню, закриті рольовим гардом" do
        subscriber = create(:user, :subscriber, organization: organization)

        get "/dashboard",
            headers: { "Authorization" => "Bearer #{subscriber.generate_token_for(:api_access)}" }

        expect(response.body).to include(%(href="#{reports_path}"))
        expect(response.body).not_to include(%(href="#{settings_path}"))
        expect(response.body).not_to include(%(href="#{audit_logs_path}"))
        expect(response.body).not_to include(%(href="#{organizations_path}"))
      end

      # 🔴 Дзеркальна половина, без якої пін вище НЕ стереже проводку: дефолт
      # fail-closed, тож забутий `current_user:` у layout ховає гейтоване від УСІХ —
      # і негативний приклад лишається зеленим. Забуту проводку ловить лише
      # позитивне твердження про роль, якій пункт належить.
      it "показує admin пункти, закриті для нижчих ролей" do
        admin = create(:user, :admin, organization: organization)

        get "/dashboard",
            headers: { "Authorization" => "Bearer #{admin.generate_token_for(:api_access)}" }

        expect(response.body).to include(%(href="#{settings_path}"))
        expect(response.body).to include(%(href="#{audit_logs_path}"))
      end

      # Геопросторова матриця віддає координати й DID живого флоту. Рядок, що
      # вирішує ЧИЙ це флот, живе в контролері — компонентна спека його не
      # бачить (там організація приходить моком). Без цього піна підміна на
      # `Organization.first` лишила б усю сюїту зеленою, а крос-тенант — живим.
      def subscribed_streams_for(who)
        get "/dashboard",
            headers: { "Authorization" => "Bearer #{who.generate_token_for(:api_access)}" }
        response.body.scan(/signed-stream-name="([^"]+)"/).flatten
                .map { |s| Turbo::StreamsChannel.verified_stream_name(s) }
      end

      # ⚠️ Двоє юзерів обовʼязкові: `organization` створюється в цьому файлі
      # першою, тож `Organization.first` їй ДОРІВНЮЄ — з одним прикладом
      # мутація на неї лишається зеленою. Ловить лише різниця відповідей.
      # [UI.4] Очікуваний набір ЦІЛОЇ сторінки, не одного компонента: `Dashboard::Home`
      # підписується на два домени своєї стрічки (третій, `ledger`, знято зрізом W1),
      # `Dashboard::Map` — на ще один.
      # Порядок = порядок рендеру.
      def expected_streams_for(org)
        %w[ews_alerts maintenance_records geospatial_matrix]
          .map { |prefix| "#{prefix}_org_#{org.id}_e#{org.stream_epoch}" }
      end

      it "subscribes each viewer to their OWN organization map stream" do
        other_organization = create(:organization)
        stranger = create(:user, organization: other_organization)

        expect(subscribed_streams_for(user)).to eq(expected_streams_for(organization))
        expect(subscribed_streams_for(stranger)).to eq(expected_streams_for(other_organization))
      end

      # 🔴 [UI.4] Рівність МНОЖИНИ, а не `include` — бо дефект цього сайту виглядає
      # як ЗАЙВИЙ стрім, і `include` його не бачить за побудовою. Кожен зайвий домен
      # у `Dashboard::Home::FEED_DOMAINS` коштує повний GET сторінки кожному глядачеві
      # на кожну чужу подію; кожен відсутній — мовчазно застарілу стрічку.
      #
      # ⚠️ Що цей пін НЕ доводить, і це треба тримати в голові: він стереже
      # відповідність набору ЦЬОМУ списку, а не складу `fetch_recent_events`. Дрейф
      # між ними лишається людською відповідальністю — сигнал у домен, якого стрічка
      # більше не показує, тут зелений. Статичного гейта на цю вісь немає: склад
      # стрічки — рантайм-масив з ORM-ланцюгів, і жоден екстрактор не виводить
      # із нього символ домену.
      it "subscribes to exactly the domains its event feed is built from" do
        expect(subscribed_streams_for(user)).to eq(expected_streams_for(organization))

        # ⊕ [DOC-T.131 · W1] Домен `ledger` (грошові транзакції) знято разом із таблицею.
        expect(Dashboard::Home::FEED_DOMAINS).to eq(%i[alerts maintenance])
      end

      it "renders map nodes only for the viewer's own geolocated trees" do
        other_organization = create(:organization)
        other_cluster = create(:cluster, organization: other_organization)
        own = create(:tree, cluster: cluster, latitude: 49.44, longitude: 32.06)
        foreign = create(:tree, cluster: other_cluster, latitude: 50.45, longitude: 30.52)
        ungeolocated = create(:tree, cluster: cluster, latitude: nil, longitude: nil)

        get "/dashboard", headers: headers

        expect(response.body).to include("map_node_#{own.id}")
        expect(response.body).not_to include("map_node_#{foreign.id}")
        expect(response.body).not_to include("map_node_#{ungeolocated.id}")
        expect(response.body).not_to include(foreign.did)
      end

      # 🔴 [UI.4] Проводку підстави доводить ЛИШЕ request-рівень: компонентна спека
      # рендерить повз маршрутизатор і повз викликача, тож вона однаково зелена й
      # тоді, коли контролер ціле взагалі не рахує (`04_06 §B.2` BP #14).
      # Стелю ріжемо `stub_const`, бо інакше приклад вимагав би 501 дерева.
      it "declares that the map shows only part of the fleet when the ceiling truncates it" do
        # ⚠️ Три ОКРЕМІ виклики, не цикл: `Tree` створює гаманець колбеком, а
        # Prosopite групує за бектрейсом — тож `3.times { create(:tree) }` читається
        # як N+1 ФІКСТУРИ й валить приклад про запит. Глушити детектор тут не можна:
        # саме він і є носієм сусідньої осі (PERF.1).
        create(:tree, cluster: cluster, latitude: 49.40, longitude: 32.06)
        create(:tree, cluster: cluster, latitude: 49.41, longitude: 32.06)
        create(:tree, cluster: cluster, latitude: 49.42, longitude: 32.06)
        stub_const("#{described_class}::MAP_NODE_LIMIT", 2)

        get "/dashboard", headers: headers

        # Ліхтар на передумову: дерев справді БІЛЬШЕ за стелю — інакше приклад
        # доводив би лише те, що зрізати не було чого.
        expect(organization.clusters.joins(:trees).count).to be_positive
        expect(response.body).to include(I18n.t("ui.measurement.coverage", measured: 2, total: 3))
      end

      it "keeps a threatened tree on the map even when it stands beyond the ceiling" do
        create(:tree, cluster: cluster, latitude: 49.40, longitude: 32.06)
        threatened = create(:tree, cluster: cluster, latitude: 49.41, longitude: 32.06)
        create(:ews_alert, tree: threatened, cluster: cluster, status: :active)
        stub_const("#{described_class}::MAP_NODE_LIMIT", 1)

        get "/dashboard", headers: headers

        nodes = Nokogiri::HTML5(response.body).css("#map_data_nodes > div").map { |node| node["data-did"] }
        expect(nodes).to eq([ threatened.did ])
      end

      # Проводка від контролера до вузла: дерево з незакритою критичною тривогою каже про неї, сусіднє — ні.
      it "marks the burning tree on the map and leaves its neighbour alone" do
        burning = create(:tree, cluster: cluster, latitude: 49.40, longitude: 32.06)
        calm = create(:tree, cluster: cluster, latitude: 49.41, longitude: 32.06)
        create(:ews_alert, :fire, tree: burning, cluster: cluster)
        create(:ews_alert, :fire, tree: calm, cluster: cluster, status: :resolved)

        get "/dashboard", headers: headers

        nodes = Nokogiri::HTML5(response.body).css("#map_data_nodes > div")
        expect(nodes.to_h { |node| [ node["data-did"], node["data-threat"] ] })
          .to eq(burning.did => "fire_detected", calm.did => nil)
      end

      # Без пожежі знак на маркері вибирає вік тривоги, а не план запиту: індекс великого лісу віддає їх за номером роду.
      it "marks a tree with two critical alerts and no fire by the older of them" do
        tree = create(:tree, cluster: cluster)
        create(:ews_alert, cluster: cluster, tree: tree, severity: :critical, alert_type: :firmware_canary_trip)
        create(:ews_alert, cluster: cluster, tree: tree, severity: :critical, alert_type: :field_audit)
        ActiveRecord::Base.connection.execute("SET LOCAL enable_seqscan = off; SET LOCAL enable_bitmapscan = off")

        get "/dashboard", headers: headers

        node = Nokogiri::HTML5(response.body).at_css("##{Dashboard::MapNode.dom_id(tree.id)}")
        expect(node["data-threat"]).to eq("firmware_canary_trip")
      end

      # Вузлів на сторінці сотні, а перечитує вона себе на кожну тривогу: повне дерево й повні його тривоги заради кількох
      # колонок і роду були більшою частиною її ціни. Записами лишаються тільки тривоги стрічки.
      it "draws the map nodes without building a record for any of them" do
        create(:ews_alert, :fire, cluster: cluster, tree: create(:tree, cluster: cluster))
        create(:ews_alert, :fire, cluster: cluster, tree: create(:tree, cluster: cluster))
        built = Hash.new(0)
        counter = ->(*, payload) { built[payload[:class_name]] += payload[:record_count] }

        ActiveSupport::Notifications.subscribed(counter, "instantiation.active_record") { get "/dashboard", headers: headers }

        expect(Nokogiri::HTML5(response.body).css("#map_data_nodes > div[data-threat]").size).to eq(2)
        expect(built.values_at("Tree", "EwsAlert")).to eq([ 0, 2 ])
      end

      # Броадкаст міняє вузол сторінки на місці, тож обидва мусять бути однією розміткою, інакше маркер мінявся б від самої
      # доставки. Сторінка малює з голих значень, броадкаст — із самого дерева.
      it "draws every node byte for byte as the broadcast of its tree does" do
        burning = create(:tree, cluster: cluster, latest_stress_index: 0.42)
        create(:ews_alert, cluster: cluster, tree: burning, severity: :critical, alert_type: :field_audit)
        create(:ews_alert, :fire, cluster: cluster, tree: burning)
        asleep = create(:tree, cluster: cluster, latitude: 50.5, status: :dormant, latest_stress_index: 0)
        create(:ews_alert, cluster: cluster, tree: asleep, severity: :medium, alert_type: :firmware_fault)
        dead = create(:tree, cluster: cluster, status: :deceased)
        create(:ews_alert, cluster: cluster, tree: dead, severity: :critical, alert_type: :firmware_canary_trip)
        create(:ews_alert, cluster: cluster, tree: dead, severity: :critical, alert_type: :field_audit)
        # Великий ліс база читає індексом, а той віддає тривоги дерева за родом, не за народженням.
        ActiveRecord::Base.connection.execute("SET LOCAL enable_seqscan = off; SET LOCAL enable_bitmapscan = off")

        get "/dashboard", headers: headers

        expect(response.body)
          .to include(*Tree.includes(:unresolved_ews_alerts).map { |tree| Dashboard::MapNode.new(tree: tree).call })
      end

      # Стрічка бере три останні тривоги: за народженням рядка вогонь, що горить ЗАРАЗ у рядку старої, у неї не
      # потрапив би зовсім.
      it "carries a fire that recurred in an old alert above the younger alerts" do
        create(:ews_alert, :fire_recurred, cluster: cluster, created_at: 40.days.ago)
        create(:ews_alert, cluster: cluster, tree: nil, created_at: 4.days.ago)
        create(:ews_alert, cluster: cluster, tree: nil, created_at: 3.days.ago)
        create(:ews_alert, cluster: cluster, tree: nil, created_at: 2.days.ago)

        get "/dashboard", headers: headers

        threats = Nokogiri::HTML5(response.body).css("span").map(&:text).grep(/Threat:/)
        expect(threats.size).to eq(3)
        expect(threats.first).to include("Fire Detected")
      end

      # Пожежа в кластері без сирени й клапана сама пише ще дві тривоги — по одній на крок, якого нема кому виконати.
      # За спільної стелі вони забирали місце вогню на сусідній ділянці.
      it "shows both burning sites, though each fire has brought its own undelivered steps" do
        sites = [ cluster, create(:cluster, organization: organization) ]
        Prosopite.pause do # запис, не запит
          sites.each { |site| EmergencyResponseService.call(create(:ews_alert, :fire, cluster: site, tree: create(:tree, cluster: site))) }
        end
        expect(EwsAlert.alert_type_emergency_response_undeliverable.count).to eq(4)

        get "/dashboard", headers: headers

        threats = Nokogiri::HTML5(response.body).css("span").map(&:text).grep(/Threat:/)
        expect(threats.grep(/Fire Detected/)).to match_array(sites.map { |site| a_string_including(site.name) })
        expect(threats).to include(/Response at Risk/)
      end

      # Кадр доїхав через пів доби, обидва кроки протоколу вже спізнились і самі стали тривогами: за часом ПОДІЇ
      # пожежа, якої ще ніхто не бачив, лягала б під них і під усе, записане відтоді.
      describe "with a fire whose frame waited out an outage" do
        let(:tree) { create(:tree, cluster: cluster) }

        before { create(:ews_alert, cluster: cluster, tree: nil, created_at: 7.minutes.ago) }

        def feed_after_the_late_frame
          log = create(:telemetry_log, tree: tree, temperature_c: 78)
          Prosopite.pause { AlertDispatchService.analyze_and_trigger!(log, received_at: 13.hours.ago) } # запис, не запит
          get "/dashboard", headers: headers
          Nokogiri::HTML5(response.body).css("span").map(&:text).grep(/Threat:|🔧|ago/)
        end

        it "carries it beside its own late steps, above an older visit, and still dates it by the fire" do
          create(:maintenance_record, maintainable: tree, user: user, performed_at: 2.hours.ago)

          expect(feed_after_the_late_frame).to match([ /minute ago/, /Response at Risk/, /minute ago/, /Response at Risk/,
                                                       /13 hours ago/, /Fire Detected/, /7 minutes ago/, /Threat:/,
                                                       /2 hours ago/, /Inspection/ ])
        end

        it "carries it when it recurred in an old alert" do
          create(:ews_alert, :fire, cluster: cluster, tree: tree, created_at: 40.days.ago)

          expect(feed_after_the_late_frame).to include(/Fire Detected/)
        end
      end

      # Роботу на дереві чи шлюзі подає й людина з іншої домівки — super_admin, що перемкнувся, чи заводський
      # оператор: стрічка належить власникові заліза, а не домівці виконавця.
      it "shows a visit to the owner of the tree or gateway, not to the home organization of its author" do
        visitor = create(:user, :super_admin, organization: create(:organization), first_name: "Orest")
        create(:maintenance_record, maintainable: create(:tree, cluster: cluster), user: visitor, action_type: :cleaning)
        create(:maintenance_record, maintainable: create(:gateway, cluster: cluster), user: visitor)
        user.update!(role: :forester)

        get "/dashboard", headers: headers
        expect(maintenance_feed).to contain_exactly(/Cleaning.*Orest/, /Inspection.*Orest/)

        colleague = create(:user, organization: visitor.organization)
        get "/dashboard", headers: { "Authorization" => "Bearer #{colleague.generate_token_for(:api_access)}" }
        expect(maintenance_feed).to be_empty
      end

      # Стирання за GDPR знімає з людини організацію й імʼя, а її візити лишаються свідченням про дерева клієнта —
      # і лишаються роботою людини, не платформи.
      it "keeps the visits of an author whose account was erased, and does not sign them by the platform" do
        author = create(:user, organization: organization)
        create(:maintenance_record, maintainable: create(:tree, cluster: cluster), user: author)
        Prosopite.pause { Gdpr::AnonymizeUserService.call(author) }
        user.update!(role: :forester)

        get "/dashboard", headers: headers

        expect(maintenance_feed).to contain_exactly("🔧 Inspection: by Unknown")
      end

      # ⚖️ [SEC.18, founder 2026-12-26] ⚠️ Проводки глядача цей приклад не судить: без нього компонент каже те саме. Її
      # стережуть два приклади вище, де лісник чекає імені.
      it "tells a customer of the work and not of the person" do
        author = create(:user, :forester, organization: organization, first_name: "Orest")
        create(:maintenance_record, maintainable: create(:tree, cluster: cluster), user: author)

        get "/dashboard", headers: headers

        expect(maintenance_feed).to contain_exactly("🔧 Inspection: by Forester")
      end

      def maintenance_feed = Nokogiri::HTML5(response.body).css("span").map(&:text).grep(/\A🔧/)

      # Візит записують і через тиждень після роботи: стрічка каже, коли його зроблено, а не коли подано.
      it "orders a visit by the moment of the work, not by its submission" do
        tree = create(:tree, cluster: cluster)
        create(:maintenance_record, maintainable: tree, user: user, performed_at: 9.days.ago, created_at: 1.minute.ago)
        create(:ews_alert, cluster: cluster, tree: nil, created_at: 2.days.ago)

        get "/dashboard", headers: headers

        feed = Nokogiri::HTML5(response.body).css("time").map(&:text)
        expect(feed).to eq([ "2 days ago", "9 days ago" ])
      end

      # Стеля в три візити ріже за тим самим часом: сьогоднішню роботу, подану раніше за три давніші, вона лишає.
      it "keeps the latest work among the three visits, however early it was submitted" do
        tree = create(:tree, cluster: cluster)
        Prosopite.pause do
          create(:maintenance_record, maintainable: tree, user: user, action_type: :cleaning,
                                      performed_at: 2.hours.ago, created_at: 1.hour.ago)
          [ 3, 4, 5 ].each do |n|
            create(:maintenance_record, maintainable: tree, user: user, performed_at: n.days.ago, created_at: n.minutes.ago)
          end
        end

        get "/dashboard", headers: headers

        expect(maintenance_feed).to match([ /Cleaning/, /Inspection/, /Inspection/ ])
      end

      it "stays silent about coverage when the whole fleet fits under the ceiling" do
        create(:tree, cluster: cluster, latitude: 49.40, longitude: 32.06)
        create(:tree, cluster: cluster, latitude: 49.41, longitude: 32.06)

        get "/dashboard", headers: headers

        expect(response.body).to include("Nodes on the map: 2")
        expect(response.body).not_to include(I18n.t("ui.measurement.coverage", measured: 2, total: 2))
      end
    end

    it "returns 401 without authentication" do
      get "/dashboard", as: :json
      expect(response).to have_http_status(:unauthorized)
    end

    # ⛔ [ARCH.84/ARCH.99] Вердикту «STABLE/LOW_RESERVE» не вимагати: `latest_voltage_mv` —
    # мВ VDDA, а за LDO 3.3 В ця шина про запас енергії мовчить, крім холодного dropout, і
    # поріг «> 3300» порівнював би величину з її ж регульованим номіналом. Найгірша форма —
    # «LOW_RESERVE» на ПОРОЖНІЙ базі: вердикт про запас там, де телеметрії немає взагалі.
    # Заборона, підстава й подія, з якою питання повертається, — `Tree` і `03_01 §1.4`.
    context "with the energy diagnostic" do
      it "не віддає вердикту про запас енергії — його нічим виміряти" do
        get "/dashboard", headers: headers, as: :json

        energy = response.parsed_body["energy"]
        expect(energy).not_to have_key("status")
        expect(energy.keys).to contain_exactly("avg_voltage")
      end

      # [ARCH.84] Назва цього приклада доти сама цементувала дефект — «на порожній
      # базі воно НУЛЬ». Нуль на шині VDDA не нейтральний: він читається БРАУНАУТОМ, тобто
      # найгірший можливий вимір, підставлений замість відсутності виміру, і
      # друкувався він на ГОЛОВНІЙ сторінці. `AVG` мовчки пропускає NULL, тож
      # порожній набір мусить лишатись `null`.
      it "лишає сире діагностичне число, а на порожній базі віддає null — не браунаут" do
        get "/dashboard", headers: headers, as: :json

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.dig("energy", "avg_voltage")).to be_nil
      end

      # ⊥ Ліхтар: число справді рахується, а не заглушене нулем назавжди.
      it "віддає середнє по активних деревах, коли телеметрія є" do
        create(:tree, cluster: cluster, status: :active, latest_voltage_mv: 4100)

        get "/dashboard", headers: headers, as: :json

        expect(response.parsed_body.dig("energy", "avg_voltage")).to be > 3300
      end
    end
  end

  # [UI.8] Проводка, а не компонент: аватар живе в `DashboardLayout`, тож
  # компонентна спека його не бачить ЗА ПОБУДОВОЮ (вона рендерить повз layout).
  # Пін позитивний навмисно — саме він падає, якщо лінк знімуть: `Users::Profile`
  # був повністю побудований і недосяжний, бо `users_me_path` не згадувався ніде.
  describe "profile door in the top bar" do
    it "renders the avatar as a link to the own-profile page" do
      get "/dashboard", headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(%(href="/users/me"))
    end
  end
end
