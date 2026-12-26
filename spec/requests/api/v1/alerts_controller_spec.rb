# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V1::AlertsController, type: :request do
  before do
    allow(AlertNotificationWorker).to receive(:perform_async)
    silence_broadcasts!(:alert_notify)
    silence_broadcasts!(:alert_update)
  end

  let(:organization) { create(:organization) }
  let(:other_organization) { create(:organization) }
  let(:user) { create(:user, :forester, organization: organization) }
  let(:api_token) { user.generate_token_for(:api_access) }
  let(:headers) { { "Authorization" => "Bearer #{api_token}" } }

  let(:own_cluster) { create(:cluster, organization: organization) }
  let(:other_cluster) { create(:cluster, organization: other_organization) }
  let!(:own_alert) { create(:ews_alert, :drought, cluster: own_cluster) }
  let!(:other_alert) { create(:ews_alert, :fire, cluster: other_cluster) }

  describe "GET /alerts" do
    it "returns only alerts belonging to the user's organization" do
      get "/alerts", headers: headers, as: :json
      expect(response).to have_http_status(:ok)

      ids = response.parsed_body["data"].map { |a| a["id"] }
      expect(ids).to include(own_alert.id)
      expect(ids).not_to include(other_alert.id)
    end

    # Кілька тривог одного батча ділять мить до мікросекунди, тож сама `created_at` порядку не
    # тримає — рядок міг піти на дві сторінки або на жодну.
    it "breaks a tie of the same moment by id" do
      moment = Time.utc(2026, 12, 20, 9)
      tied = create_list(:ews_alert, 3, :fire, cluster: own_cluster, tree: nil)
      EwsAlert.where(id: tied).update_all(created_at: moment)
      own_alert.update_columns(created_at: moment - 1.day)

      get "/alerts", headers: headers, as: :json

      expect(response.parsed_body["data"].map { |a| a["id"] }).to eq([ *tied.map(&:id).sort.reverse, own_alert.id ])
    end

    # Новий вогонь при незакритій старій тривозі пишеться в її рядок, тож за народженням рядка він стояв би найнижче.
    it "lists a fire that recurred in an old alert first, with the moment it happened" do
      crossed_at = 1.hour.ago.change(usec: 0)
      own_alert.update_columns(created_at: 2.days.ago)
      fire = create(:ews_alert, :fire_recurred, cluster: own_cluster, created_at: 40.days.ago, crossed_at: crossed_at)

      get "/alerts", headers: headers, as: :json

      rows = response.parsed_body["data"]
      expect(rows.map { |a| a["id"] }).to eq([ fire.id, own_alert.id ])
      expect(Time.iso8601(rows.first["occurred_at"])).to eq(crossed_at)
    end

    # 🔴 [TEST.12 вісь D] Обидва приклади нижче доти міряли лише `:ok` — тобто були
    # зелені з видаленим `where`. І фікстура робила їх безнадійними навіть для піна
    # на вміст: єдина СВОЯ тривога — `:drought` (severity `medium`), а `:critical`
    # лежала в ЧУЖІЙ організації, тож `severity=critical` повертав порожній набір,
    # і приклад вітав порожнечу. Фільтр перевірний лише тоді, коли є що ВІДКИНУТИ
    # всередині вже видимого набору — інакше його роботу виконує тенант-скоуп.
    it "filters by severity" do
      own_critical = create(:ews_alert, :fire, cluster: own_cluster)

      get "/alerts", params: { severity: "critical" }, headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      ids = response.parsed_body["data"].map { |a| a["id"] }
      expect(ids).to include(own_critical.id)
      expect(ids).not_to include(own_alert.id)
    end

    it "filters by cluster_id" do
      sibling_cluster = create(:cluster, organization: organization)
      sibling_alert = create(:ews_alert, :drought, cluster: sibling_cluster)

      get "/alerts", params: { cluster_id: own_cluster.id }, headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      ids = response.parsed_body["data"].map { |a| a["id"] }
      expect(ids).to include(own_alert.id)
      expect(ids).not_to include(sibling_alert.id)
    end

    # =========================================================================
    # ENUM WHITELIST: status/severity hit AR enums backed by PG columns; passing
    # a non-enum string used to surface as PG::InvalidTextRepresentation (HTTP
    # 500 + Sentry spam). Both branches now respond 400 with an i18n message.
    # =========================================================================
    it "rejects bogus status with 400" do
      get "/alerts", params: { status: "bogus_status_xx" }, headers: headers, as: :json
      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["error"]).to include("bogus_status_xx")
    end

    it "rejects bogus severity with 400" do
      get "/alerts", params: { severity: "nuclear" }, headers: headers, as: :json
      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["error"]).to include("nuclear")
    end

    it "accepts the 'resolved' status keyword" do
      own_alert.update!(status: :resolved, resolved_at: Time.current, resolved_by: user)
      get "/alerts", params: { status: "resolved" }, headers: headers, as: :json
      expect(response).to have_http_status(:ok)
      ids = response.parsed_body["data"].map { |a| a["id"] }
      expect(ids).to include(own_alert.id)
    end
  end

  describe "GET /alerts/:id" do
    it "returns a specific alert from the user's organization" do
      get "/alerts/#{own_alert.id}", headers: headers, as: :json
      expect(response).to have_http_status(:ok)

      body = response.parsed_body["data"]
      expect(body["id"]).to eq(own_alert.id)
      expect(body).to have_key("coordinates")
    end

    it "returns 404 for an alert from another organization" do
      get "/alerts/#{other_alert.id}", headers: headers, as: :json
      expect(response).to have_http_status(:not_found)
    end
  end

  # Список питає координати кожного рядка, тож шлюзи мусять приїхати одним запитом (Prosopite стереже кожен приклад).
  it "віддає в списку точку названої Королеви, а не центр ділянки" do
    queens = create_list(:gateway, 2, cluster: own_cluster, latitude: 49.1, longitude: 31.1)
    alerts = queens.map do |queen|
      create(:ews_alert, cluster: own_cluster, tree: nil, alert_type: :queen_offline, message_params: { "uid" => queen.uid })
    end

    get "/alerts", headers: headers, as: :json

    rows = response.parsed_body["data"].select { |row| alerts.map(&:id).include?(row["id"]) }
    expect(rows.map { |row| row["coordinates"].map(&:to_f) }).to eq([ [ 49.1, 31.1 ] ] * 2)
  end

  # 🔒 [SEC.36, ⚖️ founder 2026-11-04] Контракт відповіді — `AlertBlueprint`. Доти п'ять
  # JSON-гілок віддавали сирий `EwsAlert`, з `resolution_log` (нотатки оператора) і
  # `message_params` блобом. Пін — РІВНІСТЬ набору ключів: оголошені Є і сирі колонки
  # ВІДСУТНІ разом — поодинці кожна половина зелена при зламаній парі.
  describe "JSON-контракт тривоги (SEC.36)" do
    let(:contract_keys) do
      %w[id status severity alert_type created_at occurred_at resolved_at assigned_to_id assigned_at
         message coordinates actionable? cluster tree]
    end
    let(:alert_tree) { create(:tree, cluster: own_cluster) }
    let!(:curated_alert) do
      create(:ews_alert, cluster: own_cluster, tree: alert_tree, severity: :medium, status: :active)
    end

    it "віддає курований вигляд в index і show — без сирих колонок і JSONB-блобів" do
      get "/alerts", headers: headers, as: :json
      row = response.parsed_body["data"].find { |a| a["id"] == curated_alert.id }
      expect(row.keys).to match_array(contract_keys)
      expect(row["tree"].keys).to match_array(%w[id did latitude longitude])
      # Лише id і name: повний кластер віддав би `geojson_polygon` — JSONB, класифікований як PII.
      expect(row["cluster"].keys).to match_array(%w[id name])

      get "/alerts/#{curated_alert.id}", headers: headers, as: :json
      expect(response.parsed_body["data"].keys).to match_array(contract_keys)
    end

    # ⚖️ [SEC.18, founder 2026-12-26] Ключ зникає, а не стає null: null сказав би «ніхто не взяв», а тривогу взяли.
    it "замовникові каже, що тривогу взяли, а номера людини не дає" do
      curated_alert.claim!(user)
      customer = create(:user, :subscriber, organization: user.organization)
      customer_headers = { "Authorization" => "Bearer #{customer.generate_token_for(:api_access)}" }

      get "/alerts", headers: customer_headers, as: :json
      row = response.parsed_body["data"].find { |a| a["id"] == curated_alert.id }
      get "/alerts/#{curated_alert.id}", headers: customer_headers, as: :json

      [ row, response.parsed_body["data"] ].each do |alert|
        expect(alert.keys).to match_array(contract_keys - %w[assigned_to_id])
        expect(alert["assigned_at"]).to be_present
      end
    end

    it "не віддає нотатку оператора у відповіді resolve, хоча записує її в журнал" do
      note = "оператор: вогнище біля старого дуба"

      patch resolve_alert_path(curated_alert), params: { notes: note }, headers: headers, as: :json

      expect(curated_alert.reload.resolution_log.to_s).to include("вогнище")
      expect(response.parsed_body["alert"].keys).to match_array(contract_keys)
      expect(response.body).not_to include("вогнище")
    end

    it "каже у відповіді claim, кому призначено, тим самим контрактом" do
      patch claim_alert_path(curated_alert), headers: headers, as: :json

      body = response.parsed_body["alert"]
      expect(body.keys).to match_array(contract_keys)
      expect(body["assigned_to_id"]).to eq(user.id)
    end

    # `release` ділить із `claim` хелпер відповіді, але пін на гілку — окремий: інакше
    # повернення лише `release` до сирого запису лишилось би зеленим.
    it "відповідає на release тим самим контрактом" do
      curated_alert.claim!(user)

      patch release_alert_path(curated_alert), headers: headers, as: :json

      body = response.parsed_body["alert"]
      expect(body.keys).to match_array(contract_keys)
      expect(body["assigned_to_id"]).to be_nil
    end
  end

  describe "PATCH /alerts/:id/resolve" do
    # Назва обіцяє ПОБІЧНИЙ ЕФЕКТ, а не доступ, тож пін іде на сам запис: `:ok`
    # переживає й повністю знятий `resolve!`.
    it "resolves an alert belonging to the user's organization" do
      expect(own_alert.status).not_to eq("resolved")

      patch resolve_alert_path(own_alert), headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      expect(own_alert.reload.status).to eq("resolved")
    end

    it "returns 404 for an alert from another organization" do
      patch resolve_alert_path(other_alert), headers: headers, as: :json
      expect(response).to have_http_status(:not_found)
    end

    # 🔴 Тут стояло `allow(...).to receive(:resolve!).and_return(false)` + очікування 422.
    # Приклад був ВАКУУМНИЙ: `EwsAlert#resolve!` завершується літеральним `true`, а
    # `mark_resolved!` і `whiny_persistence: true` не повертають `false` — вони КИДАЮТЬ.
    # Тобто спека пінила стан, якого не існує, і давала хибну впевненість, що гілка
    # відмови покрита. Реальний шлях — тривогу вже закрито, колегою чи подвійним кліком, —
    # летів у `rescue_from StandardError` і віддавав 500. Тепер пінимо саме його.
    it "повертає 409 на повторному закритті, а не 500" do
      patch resolve_alert_path(own_alert), headers: headers, as: :json
      expect(response).to have_http_status(:ok)

      patch resolve_alert_path(own_alert), headers: headers, as: :json
      expect(response).to have_http_status(:conflict)
    end

    it "на повторному закритті з браузера редиректить, а не віддає JSON" do
      patch resolve_alert_path(own_alert), headers: headers, as: :json

      patch resolve_alert_path(own_alert), headers: headers.merge("Accept" => "text/html")

      expect(response).to redirect_to(alerts_path)
      expect(response.media_type).not_to eq("application/json")
    end

    # 🔴 Ця гілка не була покрита ЖОДНИМ прикладом — усі решта йдуть `as: :json` —
    # і саме тому вона роками цілила в `alert_{id}`, тоді як `Alerts::Row`
    # рендериться з `dom_id` = `ews_alert_{id}`. Ціль не існувала в жодній
    # сторінці, replace був тихим no-op, а видимість тримав асинхронний
    # броадкаст (який ця ж спека глушить рядком вище). Пін саме на ЦІЛЬ:
    # «віддав turbo_stream» лишався б зеленим і з мертвим ідентифікатором.
    it "targets the row's real dom_id in the turbo_stream response" do
      patch resolve_alert_path(own_alert),
            headers: headers.merge("Accept" => "text/vnd.turbo-stream.html")

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(%(target="ews_alert_#{own_alert.id}"))
      expect(response.body).not_to include(%(target="alert_#{own_alert.id}"))
    end

    # Сигнал від власного натискання вкладка відкидає, тож без цієї дії меню далі називало б старе число.
    it "tells the menu how many alerts are left, in both places the menu stands" do
      create(:ews_alert, :fire, cluster: own_cluster, tree: nil)
      get "/alerts", headers: { "Authorization" => "Bearer #{api_token}", "Accept" => "text/html" }
      menu = Nokogiri::HTML(response.body).css(Navigation::AlertCount::SELECTOR)

      patch resolve_alert_path(own_alert), headers: headers.merge("Accept" => "text/vnd.turbo-stream.html")

      stream = Nokogiri::HTML5.fragment(response.body).at_css(%(turbo-stream[targets="#{Navigation::AlertCount::SELECTOR}"]))
      left = EwsAlert.unresolved.where(cluster: own_cluster).count
      expect(menu.map { _1.text.to_i }).to eq([ left + 1 ] * 2)
      expect(stream["action"]).to eq("update")
      expect(stream.at_css("template").inner_html).to include(">#{left}<")
    end

    # Тривога про Королеву чи цілий кластер дерева не називає: рядок лишається без посилання, а не без відповіді.
    it "answers a turbo_stream resolve of an alert that names no tree" do
      treeless = create(:ews_alert, :fire, cluster: own_cluster, tree: nil)

      patch resolve_alert_path(treeless), headers: headers.merge("Accept" => "text/vnd.turbo-stream.html")

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(%(target="ews_alert_#{treeless.id}"))
      expect(response.body).not_to include("/trees/")
    end

    # 🔴 [UI.7] Тут ціль ОДНАКОВА в обох гілках (`alerts_path`), тож `redirect_to` сам
    # по собі нічого не розрізняє — дискримінатором є КЛЮЧ flash: `success` при
    # закритті ⊥ `pending` при повторному кліку (AASM::InvalidTransition → 409-гілка).
    # Доти існував лише перший приклад, і його єдиним твердженням був «якийсь 3xx»,
    # тобто дві протилежні події сюїта бачила однаково. Пара нижче — взаємні мутації.
    it "redirects a successful HTML resolve back to the list, flagged as success" do
      patch resolve_alert_path(own_alert),
            headers: { "Authorization" => "Bearer #{api_token}", "Accept" => "text/html" }

      expect(response).to redirect_to(alerts_path)
      expect(flash[:success]).to be_present
      expect(flash[:pending]).to be_blank
      expect(own_alert.reload.status).to eq("resolved")
    end

    it "flags a SECOND resolve as pending, not as success" do
      own_alert.update!(status: :resolved, resolved_at: Time.current, resolved_by: user)

      patch resolve_alert_path(own_alert),
            headers: { "Authorization" => "Bearer #{api_token}", "Accept" => "text/html" }

      expect(response).to redirect_to(alerts_path)
      expect(flash[:pending]).to be_present
      expect(flash[:success]).to be_blank
    end
  end

  context "with format.html responses" do
    let(:html_headers) do
      { "Authorization" => "Bearer #{api_token}", "Accept" => "text/html" }
    end

    it "renders HTML for index" do
      get "/alerts", headers: html_headers
      expect(response).to have_http_status(:ok)
      expect(response.content_type).to include("text/html")
    end

    # [UI.7] Проводку фільтра в посилання тримає лише цей шар: компонент дістає його готовим.
    # Чужий ключ запиту (`script_name`) для маршрут-хелпера був би опцією, тож їхати не сміє.
    it "друга сторінка лишається під тим самим фільтром" do
      create_list(:ews_alert, 21, :fire, cluster: own_cluster, tree: nil)

      get "/alerts", params: { severity: "critical", script_name: "/evil" }, headers: html_headers

      expect(Nokogiri::HTML(response.body).at_css("a[rel=next]")["href"]).to eq("/alerts?page=2&severity=critical")
    end

    # Рівень — інша вісь, ніж кластер: чип, що мовчки скидав кластер, показував би тривоги чужих секторів під тим самим заголовком.
    it "чипи рівня лишають список у межах того самого кластера" do
      get "/alerts", params: { cluster_id: own_cluster.id, severity: "medium" }, headers: html_headers

      chips = Nokogiri::HTML5(response.body).css("main a[href^='/alerts?']").map { |chip| Rack::Utils.parse_query(URI(chip["href"]).query) }
      expect(chips).to include({ "cluster_id" => own_cluster.id.to_s, "severity" => "critical" }, { "cluster_id" => own_cluster.id.to_s })
      expect(chips).to all(include("cluster_id" => own_cluster.id.to_s))
    end

    it "масив кластерів не звужує список і не каже, що звузив" do
      neighbour = create(:ews_alert, :drought, cluster: create(:cluster, organization: organization))

      get "/alerts?cluster_id[]=#{own_cluster.id}", headers: html_headers

      expect(response.body).to include("/alerts/#{own_alert.id}", "/alerts/#{neighbour.id}")
      expect(response.body).not_to include(I18n.t("ui.filter_notice.filtered"))
    end

    # [ARCH.31] ЦІЛЬ посилання, і довести її може лише цей шар: компонентна спека
    # рендерить повз маршрутизатор І повз викликача, тож вона однаково зелена,
    # коли `Alerts::Index` забуде передати `linked:`. Доти `alert_path` не мав у
    # всьому `app/` ЖОДНОГО виклику — маршрут `GET /alerts/:id` існував, рендерив
    # SOP-панель, і дістатись її можна було тільки набравши адресу руками.
    it "реєстр веде на сторінку тривоги — вхід на SOP існує в розмітці" do
      get "/alerts", headers: html_headers
      expect(response.body).to include("href=\"/alerts/#{own_alert.id}\"")
    end

    # HTML-рендер `show` не пінив ЖОДЕН приклад цього файлу — усі йшли `as: :json`,
    # тобто найдорожча половина сторінки (операційний runbook) трималась виключно
    # на компонентній спеці, яка ходить повз контролер і повз `render_dashboard`.
    it "сторінка тривоги віддає HTML із SOP-панеллю" do
      get "/alerts/#{own_alert.id}", headers: html_headers

      expect(response).to have_http_status(:ok)
      expect(response.content_type).to include("text/html")
      expect(response.body).to include(I18n.t("alerts.show.sop.title"))
      expect(response.body).to include(I18n.t("alerts.show.sop.steps.acknowledge.title"))
    end

    # Провід контролера: компонент шлюзу сам не шукає, і без аргументу кнопка мовчки вела б на форму дерева.
    it "сторінка тривоги про шлюз веде лісника на запис саме про нього" do
      gateway = create(:gateway, cluster: own_cluster)
      alert = create(:ews_alert, cluster: own_cluster, tree: nil, message_params: { "uid" => gateway.uid })

      get "/alerts/#{alert.id}", headers: html_headers

      expect(response.body).to include("maintainable_id=#{gateway.id}&maintainable_type=Gateway")
    end

    # Закриття міняє всю сторінку тривоги — хто закрив, виконавець, бейдж, — а не самий рядок. Сигнал від власного
    # натискання вкладка пропускає (Turbo впізнає свій номер запиту), тож відповіддю мусить бути сама сторінка.
    describe "«Закрити» на сторінці самої тривоги" do
      def close_form_on(path)
        get path, headers: html_headers
        Nokogiri::HTML5(response.body).at_css("#ews_alert_#{own_alert.id} form")["action"]
      end

      # Turbo просить обидва формати, потік — першим.
      def press(action)
        patch action, headers: html_headers.merge("Accept" => "text/vnd.turbo-stream.html, text/html, application/xhtml+xml")
      end

      it "відповідає нею ж, а не самим рядком" do
        press close_form_on("/alerts/#{own_alert.id}")

        expect(response).to redirect_to(alert_path(own_alert))
        expect(flash[:success]).to eq("Alert ##{own_alert.id} closed.")
        expect(own_alert.reload.status).to eq("resolved")
      end

      # Там і видно, хто встиг; у списку закритої вже немає.
      it "лишає на ній і того, кого випередив колега" do
        action = close_form_on("/alerts/#{own_alert.id}")
        own_alert.resolve!(user: create(:user, :forester, organization: organization))

        press action

        expect(response).to redirect_to(alert_path(own_alert))
        expect(flash[:pending]).to be_present
      end

      it "а в списку міняє сам рядок, на місці" do
        press close_form_on("/alerts")

        expect(response.media_type).to eq("text/vnd.turbo-stream.html")
        expect(response.body).to include(%(target="ews_alert_#{own_alert.id}"))
      end
    end

    # Підказка протоколу обіцяє, що закриття записує оператора й час, — а прочитати цей запис не було де.
    describe "закрита тривога" do
      before { own_alert.resolve!(user: user, notes: "помилково, пожежі не бачив") }

      it "досяжна з реєстру — і в межах того самого кластера" do
        get "/alerts", params: { cluster_id: own_cluster.id }, headers: html_headers
        chip = Nokogiri::HTML5(response.body).css("main a").find { |link| link["href"].include?("status=resolved") }
        expect(chip).to be_present, "у реєстрі немає входу до закритих тривог"

        get chip["href"], headers: html_headers
        expect(response.body).to include("/alerts/#{own_alert.id}")
        expect(Nokogiri::HTML5(response.body).at_css("main a[aria-current='true']")["href"]).to eq(chip["href"])
      end

      it "каже, хто, коли й чому її закрив, — і не каже, що її ніхто не взяв" do
        get "/alerts/#{own_alert.id}", headers: html_headers

        closing = Nokogiri::HTML5(response.body).at_css("section[aria-labelledby='closing-heading']")
        expect(closing.text).to include("Dmytro Bondarenko", "помилково, пожежі не бачив",
                                        SilkenNet::MomentLabel.call(own_alert.resolved_at, zone: own_cluster.time_zone))
        expect(response.body).not_to include(I18n.t("alerts.show.assignment.unassigned"))
      end

      # Лісник подав запис, адмін правкою вписав у нього тривогу: хто з двох її закрив, запис не памʼятає — але то люди.
      it "закриту записом, який правили двоє, системі не приписує, а веде до самого запису" do
        tree = create(:tree, cluster: own_cluster)
        fire = create(:ews_alert, :fire, cluster: own_cluster, tree: tree, created_at: 1.day.ago)
        record = create(:maintenance_record, user: user, maintainable: tree, ews_alert: fire,
                                             edited_by_ids: [ create(:user, :admin, organization: organization).id ])
        EcosystemHealingWorker.new.perform(record.id)

        get "/alerts/#{fire.id}", headers: html_headers

        closing = Nokogiri::HTML5(response.body).at_css("section[aria-labelledby='closing-heading']")
        expect(closing.text).to include("Unknown", "Restored by maintenance (record ##{record.id})")
        expect(closing.text).not_to include("System")
        expect(closing.css("a").map { |link| link["href"] }).to eq([ "/maintenance_records/#{record.id}" ])
      end
    end

    # Лист і JSON точку вже мали, а людина на сторінці тривоги читала «виряджайте польовий аудит» — без слова, куди.
    describe "куди їхати" do
      let(:polygon) { { "type" => "Polygon", "coordinates" => [ [ [ 31.0, 49.0 ], [ 32.0, 49.0 ], [ 32.0, 50.0 ], [ 31.0, 50.0 ] ] ] } }

      def place_of(alert)
        get "/alerts/#{alert.id}", headers: html_headers
        Nokogiri::HTML5(response.body).at_css("section[aria-labelledby='location-heading']")
      end

      it "точка дерева — з посиланням на мапу, на саме дерево й на його сектор" do
        tree = create(:tree, cluster: own_cluster, latitude: 49.41123, longitude: 31.82456)
        place = place_of(create(:ews_alert, :fire, cluster: own_cluster, tree: tree))

        expect(place.text).to include("Coordinates", "49.41123, 31.82456")
        expect(place.css("a").map { |link| link["href"] })
          .to include("https://www.google.com/maps?q=49.41123,31.82456", "/trees/#{tree.id}", "/clusters/#{own_cluster.id}")
      end

      it "точка Королеви, яку тривога називає, — з посиланням на неї" do
        own_cluster.update!(geojson_polygon: polygon)
        queen = create(:gateway, cluster: own_cluster, latitude: 49.41123, longitude: 31.82456)
        place = place_of(create(:ews_alert, cluster: own_cluster, tree: nil, alert_type: :queen_offline, message_params: { "uid" => queen.uid }))

        expect(place.text).to include("Coordinates", "49.41123, 31.82456")
        expect(place.css("a").map { |link| link["href"] }).to include("/gateways/#{queen.id}")
      end

      # Поламаний актуатор стоїть на шлюзі: точка є, а патруль їхав би в центр сектора.
      it "точка шлюзу, на якому стоїть актуатор, — і польовий аудит про нього ж" do
        own_cluster.update!(geojson_polygon: polygon)
        queen = create(:gateway, cluster: own_cluster, latitude: 49.41123, longitude: 31.82456)
        create(:actuator, gateway: queen).require_maintenance!("CoAP timeout")
        fault = EwsAlert.alert_type_hardware_fault.sole
        place = place_of(fault)

        expect(place.text).to include("Coordinates", "49.41123, 31.82456")
        expect(place.css("a").map { |link| link["href"] }).to include("/gateways/#{queen.id}")
        expect(Nokogiri::HTML5(response.body).css("a").map { |link| link["href"] })
          .to include("/maintenance_records/new?ews_alert_id=#{fault.id}&maintainable_id=#{queen.id}&maintainable_type=Gateway")
      end

      # Королева — рухома: перевезли її до іншого клієнта, а `uid` у старій тривозі лишився.
      it "Королеви, що стоїть тепер в іншій організації, не видає — ні сторінкою, ні списком" do
        own_cluster.update!(geojson_polygon: polygon)
        moved = create(:gateway, cluster: create(:cluster, organization: create(:organization)), latitude: 51.5, longitude: 30.5)
        alert = create(:ews_alert, cluster: own_cluster, tree: nil, alert_type: :queen_offline, message_params: { "uid" => moved.uid })
        place = place_of(alert)

        expect(place.text).to include("Sector centre", "49.5, 31.5")
        expect(place.at_css("a[href^='/gateways/']")).to be_nil

        get "/alerts", headers: headers, as: :json
        expect(response.parsed_body["data"].find { |row| row["id"] == alert.id }["coordinates"]).to eq([ 49.5, 31.5 ])
      end

      it "центр ділянки — під власним імʼям, а не як місце події" do
        own_cluster.update!(geojson_polygon: polygon)
        place = place_of(create(:ews_alert, cluster: own_cluster, tree: nil))

        expect(place.text).to include("Sector centre: 49.5, 31.5")
        expect(place.text).not_to include("Coordinates")
      end

      # [SEC.36, ⚖️ 2026-10-24] У чужий домен центр кластера їде з чотирма знаками — рівно з тими, що друкує сторінка.
      it "центр ділянки не точніший за чотири знаки — ні на сторінці, ні в посиланні на мапу" do
        own_cluster.update!(geojson_polygon: { "type" => "Polygon", "coordinates" => [ [ [ 31.0, 49.0 ], [ 32.12345, 49.0 ], [ 32.12345, 50.98765 ], [ 31.0, 50.98765 ], [ 31.0, 49.0 ] ] ] })
        place = place_of(create(:ews_alert, cluster: own_cluster, tree: nil))

        expect(place.at_css("a[href*='google']")["href"]).to eq("https://www.google.com/maps?q=49.9938,31.5617")
        expect(place.text).to include("49.9938, 31.5617")
      end

      it "без жодної точки каже це словами й на мапу не веде" do
        place = place_of(create(:ews_alert, cluster: own_cluster, tree: nil))

        expect(place.text).to include("No coordinates yet: the sector is not mapped.")
        expect(place.at_css("a[href*='google']")).to be_nil
      end
    end

    # Дзеркало піна `telemetry_controller_spec` / `dashboard_controller_spec`:
    # єдиний рядок, що вирішує ЧИЯ організація, живе в контролері, і компонентна
    # спека його не бачить (вона дістає організацію моком). Підписане імʼя стріму —
    # це capability-токен, тож видача чужого = крос-тенант живих тривог, якого
    # HTTP-відповідь не показує: витік їде вебсокетом уже після підписки.
    # ⚠️ Двоє глядачів обовʼязкові: `organization` створюється в цьому файлі
    # першою, тож підміна на `Organization.first` дорівнює їй і однокористувацький
    # приклад лишився б зеленим. Ловить лише РІЗНИЦЯ. `eq` (не `include`) тримає
    # заразом і другу половину — жодного ЗАЙВОГО стріму на сторінці.
    def subscribed_streams_for(who, path = "/alerts")
      get path,
          headers: { "Authorization" => "Bearer #{who.generate_token_for(:api_access)}", "Accept" => "text/html" }
      response.body.scan(/signed-stream-name="([^"]+)"/).flatten
              .map { |name| Turbo::StreamsChannel.verified_stream_name(name) }
    end

    it "subscribes each viewer to their OWN organization alert stream" do
      stranger = create(:user, :forester, organization: other_organization)

      expect(subscribed_streams_for(user))
        .to eq([ "ews_alerts_org_#{organization.id}_e#{organization.stream_epoch}" ])
      expect(subscribed_streams_for(stranger))
        .to eq([ "ews_alerts_org_#{other_organization.id}_e#{other_organization.stream_epoch}" ])
    end

    # Тривогу закрив колега, а відкрита в телефоні сторінка далі пропонувала «Закрити» і «Взяти на себе». `catch_up` —
    # бо телефон тим часом спить (механіка — `live_page_catch_up_spec`).
    it "subscribes each viewer of an alert's own page to their OWN organization alert stream, and lets it catch up" do
      stranger = create(:user, :forester, organization: other_organization)

      expect(subscribed_streams_for(user, "/alerts/#{own_alert.id}"))
        .to eq([ "ews_alerts_org_#{organization.id}_e#{organization.stream_epoch}" ])
      expect(Nokogiri::HTML5(response.body).at_css("turbo-cable-stream-source[catch_up]")).to be_present
      expect(subscribed_streams_for(stranger, "/alerts/#{other_alert.id}"))
        .to eq([ "ews_alerts_org_#{other_organization.id}_e#{other_organization.stream_epoch}" ])
    end
  end

  context "with turbo_stream format" do
    # [TEST.10] Приклад приймав `{200, 406, 500}` під підставою «Phlex може не
    # дорендеритись», тобто не міг сказати навіть того, чи відповідь взагалі
    # Turbo-стрім. А несуче тут саме ЦІЛЬ: доти контролер писав рукописний
    # `alert_#{id}`, якого не існувало ні на одній сторінці, і `replace` був
    # тихим no-op — тож пін мусить тримати `target`, а не факт виклику.
    it "replaces the alert row in place with its resolved state" do
      patch resolve_alert_path(own_alert),
            headers: headers.merge("Accept" => "text/vnd.turbo-stream.html")

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/vnd.turbo-stream.html")
      expect(response.body).to include(%(action="replace"))
      expect(response.body).to include(%(target="ews_alert_#{own_alert.id}"))
      expect(response.body).to include("✓ Closed")
      expect(response.body).not_to include(I18n.t("alerts.row.acknowledge"))
    end

    # [ARCH.31] Замінений рядок стоїть у РЕЄСТРІ, тож мусить донести туди й
    # контекст: без `linked:` підтверджена тривога мовчки втрачала б єдиний вхід
    # на власну SOP-сторінку — саме там, де оператор щойно діяв, і саме тоді,
    # коли runbook потрібен. Дефолт компонента fail-closed, тож пропущений kwarg
    # тут не падає, а тихо звужує — його ловить рівно цей рядок.
    it "замінений рядок ЗБЕРІГАЄ вхід на сторінку тривоги" do
      patch resolve_alert_path(own_alert),
            headers: headers.merge("Accept" => "text/vnd.turbo-stream.html")

      expect(response.body).to include("href=\"/alerts/#{own_alert.id}\"")
    end
  end

  # [E.20] Диспетчеризація. Коди РІЗНІ й не взаємозамінні: 409 = стан зайнятий
  # (конфлікт), 403 = стан коректний, бракує ПРАВА. Пінимо саме їх, бо саме на
  # цій парі різниця між «спробуй пізніше» і «тобі не можна».
  describe "PATCH /alerts/:id/claim та /release" do
    let(:other_forester) { create(:user, :forester, organization: organization) }
    let(:other_token) { other_forester.generate_token_for(:api_access) }
    let(:other_headers) { { "Authorization" => "Bearer #{other_token}" } }

    it "записує виконавця й момент приєднання" do
      patch claim_alert_path(own_alert), headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      expect(own_alert.reload.assignee).to eq(user)
      expect(own_alert.assigned_at).to be_present
    end

    it "віддає 409 на тривогу, яку вже взяв інший лісник" do
      own_alert.claim!(user)

      patch claim_alert_path(own_alert), headers: other_headers, as: :json

      expect(response).to have_http_status(:conflict)
      expect(own_alert.reload.assignee).to eq(user)
    end

    it "віддає 403 на спробу відпустити чуже" do
      own_alert.claim!(user)

      patch release_alert_path(own_alert), headers: other_headers, as: :json

      expect(response).to have_http_status(:forbidden)
      expect(own_alert.reload.assignee).to eq(user)
    end

    it "відпускає власну тривогу й чистить ОБИДВІ половини" do
      own_alert.claim!(user)

      patch release_alert_path(own_alert), headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      expect(own_alert.reload.assignee).to be_nil
      expect(own_alert.assigned_at).to be_nil
    end

    # [UI.6/SEC] Обидва `before_action` перелічують екшени ПОІМЕННО, тож нова дія
    # їде без гарда доти, доки її туди не допишуть — і мовчки. Цей пін і є носієм
    # правила: subscriber (read-only роль) не диспетчеризує бойові тривоги.
    it "не пускає subscriber до диспетчеризації" do
      subscriber = create(:user, :subscriber, organization: organization)
      subscriber_headers = { "Authorization" => "Bearer #{subscriber.generate_token_for(:api_access)}" }

      patch claim_alert_path(own_alert), headers: subscriber_headers

      expect(response).to have_http_status(:forbidden)
      expect(own_alert.reload.assigned_to_id).to be_nil
    end

    # Асоціативний скоуп `set_alert` — чужа тривога не матеріалізується взагалі
    # (404 без оракула існування), тож диспетчеризація крос-тенантно недосяжна.
    it "не бачить чужу тривогу" do
      patch claim_alert_path(other_alert), headers: headers

      expect(response).to have_http_status(:not_found)
      expect(other_alert.reload.assigned_to_id).to be_nil
    end
  end
end
