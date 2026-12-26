# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V1::TreesController, type: :request do
  before do
    silence_broadcasts!(:tree_map)
  end

  # Справжній Pagy, не OpenStruct-двійник: той дописував `vars` і публічний `series`,
  # а `last` брав незалежно від `count` — клас TEST.12 (`pagy_fixture_is_real_spec.rb`).
  def build_chronicle_pagy(page: 1, limit: 20, count: 2)
    Pagy::Offset.new(count: count, page: page, limit: limit)
  end

  def build_chronicle_entry(title:, date:, **attributes)
    OpenStruct.new(
      {
        title: title,
        description: "Entry description",
        event_type: :telemetry,
        icon: "🌿",
        severity: :info,
        source_type: "TelemetryLog",
        source_id: 123,
        date: date
      }.merge(attributes)
    )
  end

  let(:organization) { create(:organization) }
  let(:other_organization) { create(:organization) }
  let(:user) { create(:user, organization: organization) }
  let(:api_token) { user.generate_token_for(:api_access) }
  let(:headers) { { "Authorization" => "Bearer #{api_token}" } }
  let(:html_headers) { headers.merge("Accept" => "text/html") }

  let(:own_cluster) { create(:cluster, organization: organization) }
  let(:other_cluster) { create(:cluster, organization: other_organization) }
  let!(:own_tree) { create(:tree, cluster: own_cluster) }
  let!(:other_tree) { create(:tree, cluster: other_cluster) }

  describe "GET /clusters/:cluster_id/trees" do
    it "returns trees from a cluster in the user's organization" do
      get "/clusters/#{own_cluster.id}/trees", headers: headers, as: :json
      expect(response).to have_http_status(:ok)

      ids = response.parsed_body["data"].map { |t| t["id"] }
      expect(ids).to include(own_tree.id)
    end

    it "returns pagination metadata" do
      get "/clusters/#{own_cluster.id}/trees", headers: headers, as: :json
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["pagy"]).to include("page", "count", "pages")
    end

    it "returns 404 for a cluster from another organization" do
      get "/clusters/#{other_cluster.id}/trees", headers: headers, as: :json
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "GET /trees/:id" do
    # Приймальний тракт кладе рядок разом із міткою, і без неї рядка сторінка не бере (`Tree#latest_telemetry_log`).
    def hear!(**reading)
      create(:telemetry_log, tree: own_tree, **reading)
      own_tree.mark_seen!
    end

    it "returns a tree belonging to the user's organization" do
      get "/trees/#{own_tree.id}", headers: headers, as: :json
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["tree"]["id"]).to eq(own_tree.id)
    end

    # [ARCH.84] Приклад сам зізнавався в назві («with null values») і водночас
    # вимагав `eq(0)` від однієї з чотирьох величин. Нуль тут не нейтральний:
    # `z` — координата атрактора Лоренца, а `CRITICAL_Z_MIN` = 2.0, тож нуль
    # читається як статус `stress`, приписаний вузлу, який просто
    # ніколи не виходив в ефір. Три сусідні поля були чесні весь час.
    it "includes telemetry data with null values when no logs exist" do
      get "/trees/#{own_tree.id}", headers: headers, as: :json
      expect(response).to have_http_status(:ok)
      telemetry = response.parsed_body["telemetry"]
      expect(telemetry["z_value"]).to be_nil
      expect(telemetry["temperature"]).to be_nil
      expect(telemetry["voltage"]).to be_nil
      expect(telemetry["last_sync"]).to be_nil
    end

    # ⊥ Ліхтар до піна вище: сам лише `be_nil` не розрізняє «не виміряно» і
    # «виміряний нуль», а нуль тут ДОСЯЖНИЙ — без цієї пари фікс, що поверне
    # `|| 0`, червонив би рівно один приклад і читався б як регресія формату.
    it "reports a measured zero z_value as zero, not as absence" do
      hear!(z_value: 0.0)

      get "/trees/#{own_tree.id}", headers: headers, as: :json
      expect(response.parsed_body.dig("telemetry", "z_value").to_f).to eq(0.0)
      expect(response.parsed_body.dig("telemetry", "z_value")).not_to be_nil
    end

    it "includes telemetry data when logs exist" do
      hear!(z_value: 1.5, temperature_c: 25.0, voltage_mv: 3500)

      get "/trees/#{own_tree.id}", headers: headers, as: :json
      expect(response).to have_http_status(:ok)
      telemetry = response.parsed_body["telemetry"]
      expect(telemetry["z_value"].to_f).to eq(1.5)
      expect(telemetry["temperature"].to_f).to eq(25.0)
      expect(telemetry["voltage"].to_i).to eq(3500)
      expect(telemetry["last_sync"]).to be_present
    end

    it "returns 404 for a tree from another organization" do
      get "/trees/#{other_tree.id}", headers: headers, as: :json
      expect(response).to have_http_status(:not_found)
    end

    # [SEC.36 ⚖️ founder 2026-09-07] Ключ `insights` доти віддавав СИРУ реляцію —
    # сім рядків × девʼятнадцять колонок, тобто 133 значення, з яких сторінка не
    # показує жодного напряму. Найдорожче серед них — `fraud_detected`: HTML не
    # має його ВЗАГАЛІ (у хроніці він живе лише як гілка тексту й `severity`),
    # тобто антифрод-присуд про дерево їхав клієнтові прапорцем.
    # ⚠️ Обидві половини несучі, і саме тому вони в ОДНОМУ прикладі: позитивна
    # доводить, що екран не збіднів; негативна — що поверхня звузилась. ⛔ Окремо
    # пінується ВІДСУТНІСТЬ обох JSONB-блобів: реєстр PII класифікує колонки й до
    # вмісту JSONB сліпий за побудовою, тож блоб віддав би те, чого ніхто не
    # перелічував — рівно клас, проти якого стоїть блупринт.
    it "віддає інсайти РІВНО тим переліком, який друкує сторінка — без сирих блобів" do
      create(:ai_insight, analyzable: own_tree, probability_score: 0.7,
                          prediction_data: { "yield_impact" => -0.04, "internal_note" => "не для клієнта" },
                          reasoning: { "avg_z" => 2.4 }, fraud_detected: true)

      get "/trees/#{own_tree.id}", headers: headers, as: :json

      row = response.parsed_body["insights"].first
      aggregate_failures do
        expect(row).to include("id", "insight_type", "target_date", "summary",
                               "probability_score", "stress_index")
        expect(row["yield_impact"].to_f).to eq(-0.04)
        expect(row.keys).not_to include("fraud_detected", "source_log_ids", "model_source",
                                        "recommendation", "prediction_data", "reasoning",
                                        "analyzable_id", "analyzable_type")
      end
    end
  end

  describe "GET /trees/:id/chronicle" do
    let(:chronicle_pagy) { build_chronicle_pagy(page: 2, count: 21) }
    let(:dated_entry) do
      build_chronicle_entry(
        title: "Telemetry Logged",
        date: Time.zone.parse("2025-04-25 10:30:00 UTC"),
        description: "Stable readings",
        severity: :warning,
        source_id: 77
      )
    end
    let(:undated_entry) do
      build_chronicle_entry(
        title: "Maintenance Scheduled",
        date: nil,
        description: "Awaiting technician",
        event_type: :maintenance,
        icon: "🔧",
        source_type: "MaintenanceRecord",
        source_id: 99
      )
    end
    let(:expected_json_response) do
      {
        "data" => [
          {
            "date" => "2025-04-25T10:30:00Z",
            "event_type" => "telemetry",
            "icon" => "🌿",
            "title" => "Telemetry Logged",
            "description" => "Stable readings",
            "severity" => "warning",
            "source_type" => "TelemetryLog",
            "source_id" => 77
          },
          {
            "date" => nil,
            "event_type" => "maintenance",
            "icon" => "🔧",
            "title" => "Maintenance Scheduled",
            "description" => "Awaiting technician",
            "severity" => "info",
            "source_type" => "MaintenanceRecord",
            "source_id" => 99
          }
        ],
        "pagy" => {
          "page" => 2,
          "limit" => 20,
          "count" => 21,
          "pages" => 2
        },
        "older_not_shown" => 7
      }
    end

    before do
      allow(TreeChronicleService).to receive(:call).and_return(
        { entries: [ dated_entry, undated_entry ], pagy: chronicle_pagy, older_not_shown: 7 }
      )
    end

    it "returns chronicle entries and pagination metadata as JSON" do
      get "/trees/#{own_tree.id}/chronicle", params: { page: 2 }, headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      expect(TreeChronicleService).to have_received(:call).with(tree: own_tree, viewer: user, page: "2", per_page: 20)
      expect(response.parsed_body).to eq(expected_json_response)
    end

    it "renders the chronicle turbo frame as HTML" do
      get "/trees/#{own_tree.id}/chronicle", headers: html_headers

      expect(response).to have_http_status(:ok)
      expect(response.content_type).to include("text/html")
      expect(TreeChronicleService).to have_received(:call).with(tree: own_tree, viewer: user, page: nil, per_page: 20)
    end

    it "returns 404 for a tree from another organization" do
      get "/trees/#{other_tree.id}/chronicle", headers: headers, as: :json

      expect(response).to have_http_status(:not_found)
    end
  end

  # ⚖️ [SEC.18, founder 2026-12-26] Глядача мусять дістати обидві половини сторінки: журнал робіт і життєпис.
  describe "імʼя й слова техніка на сторінці дерева" do
    before do
      author = create(:user, :forester, organization: organization, first_name: "Taras", last_name: "Vernydub")
      create(:maintenance_record, maintainable: own_tree, user: author, action_type: :inspection, performed_at: 1.day.ago,
                                  notes: "Resin on the north side of the stem.")
    end

    [ [ "журнал робіт", "", "text/html" ], [ "життєпис", "/chronicle", "text/html" ],
      [ "життєпис у JSON", "/chronicle", "application/json" ] ].each do |surface, path, type|
      it "#{surface}: замовник бачить роботу, а не людину" do
        get "/trees/#{own_tree.id}#{path}", headers: headers.merge("Accept" => type)

        expect(response.body).to include("Inspection")
        expect(response.body).not_to match(/Vernydub|Resin/)
      end

      it "#{surface}: лісник бачить обох" do
        user.update!(role: :forester)
        get "/trees/#{own_tree.id}#{path}", headers: headers.merge("Accept" => type)

        expect(response.body).to include("Vernydub", "Resin")
      end
    end

    it "година роботи в JSON — лише лісникові: замовникові сторінка дерева друкує саму дату" do
      visit = -> { get "/trees/#{own_tree.id}/chronicle", headers: headers, as: :json
                   response.parsed_body["data"].find { |entry| entry["event_type"] == "maintenance" }["date"] }

      expect(visit.call).to match(/\A\d{4}-\d\d-\d\d\z/)
      user.update!(role: :forester)
      expect(visit.call).to match(/T\d\d:\d\d:\d\d/)
    end
  end

  # Двадцять робіт під заголовком читались би як увесь журнал дерева.
  it "says how many maintenance records the ledger does not show" do
    tree = create(:tree, cluster: own_cluster)
    Prosopite.pause { create_list(:maintenance_record, 21, user: user, maintainable: tree) }

    get "/trees/#{tree.id}", headers: html_headers

    expect(response.body).to include("20 of 21 shown")
  end

  # Імʼя техніка читають усі, хто в організації власника працює в лісі, — а його пошта їм не належить.
  it "never shows the address of a nameless technician from another organization" do
    user.update!(role: :forester)
    outsider = create(:user, :super_admin, organization: other_organization, first_name: nil, last_name: nil)
    tree = create(:tree, cluster: own_cluster)
    create_list(:maintenance_record, 2, user: outsider, maintainable: tree)

    get "/trees/#{tree.id}", headers: html_headers
    ledger = Nokogiri::HTML5(response.body).css("tbody tr td:first-child").map(&:text)
    get "/trees/#{tree.id}/chronicle", headers: headers, as: :json
    chronicle = response.parsed_body["data"].pluck("description")

    expect(ledger).to eq([ "Unknown" ] * 2)
    expect(chronicle).to all(start_with("Technician Unknown"))
  end

  context "with format.html responses" do
    # [UI.3] 🔴 Ліхтар на РОЗМІР колекції, а не декорація навколо smoke-піна.
    # Prosopite сканує КОЖЕН request-приклад (`rails_helper`), але ловить лише
    # ПОВТОРЕНИЙ запит — тобто йому потрібні щонайменше ДВА рядки. Доти ця
    # сторінка рендерилась із рівно одним деревом, і детектор мовчав не тому, що
    # N+1 не було, а тому, що не було другого рядка: `Trees::Index#tree_status_led`
    # кликав `under_threat?` на кожен рядок, і кожен виклик бив у БД власним
    # EXISTS. Гейт існував, знезброїла його ФІКСТУРА.
    # ⛔ Не зводь колекцію назад до одного запису: приклад лишиться зеленим, але
    # перестане щось міряти — а порожній/одиничний скоуп невідрізнимий від
    # «дефекту немає» ([`04_06 §B.1`](04_06_Testing_Guide_and_Coverage)).
    it "renders HTML for index" do
      # `Prosopite.pause` — рівно на ПІДГОТОВКУ, ніколи на запит: `Tree` має
      # `ensure_calibration` в `after_create`, тож саме
      # створення двох дерев виглядає для детектора як N+1 (усталений патерн,
      # прецедент — `spec/integration/insight_aggregation_flow_spec.rb`). Межа
      # несуча: `resume` мусить стояти ДО `get`, інакше пауза знезброїть рівно ту
      # перевірку, заради якої фікстуру й розширено.
      Prosopite.pause
      siblings = create_list(:tree, 2, cluster: own_cluster, status: :active)
      create(:ews_alert, tree: siblings.first, cluster: own_cluster, status: :active)
      Prosopite.resume

      get "/clusters/#{own_cluster.id}/trees", headers: html_headers

      expect(response).to have_http_status(:ok)
      expect(response.content_type).to include("text/html")
      # Сітка друкує ХВІСТ ідентифікатора (`did.last(6)`), не весь — ліхтар
      # мусить питати те, що сторінка справді виводить, інакше він міряє власну
      # здогадку про розмітку.
      siblings.each { |tree| expect(response.body).to include(tree.did.last(6)) }
    end

    # Хроніка внизу вантажиться окремим фреймом, а дуга стресу без виміру не малюється: доти сторінка дерева, що
    # горить, про пожежу не казала нічого.
    it "says at the top which alerts are active on the tree, the critical one first, and leads to them" do
      fault = create(:ews_alert, tree: own_tree, cluster: own_cluster, severity: :low, alert_type: :firmware_fault)
      fire = create(:ews_alert, :fire, tree: own_tree, cluster: own_cluster, created_at: 2.hours.ago)
      closed = create(:ews_alert, tree: own_tree, cluster: own_cluster, status: :resolved, resolved_at: 1.hour.ago)

      get "/trees/#{own_tree.id}", headers: html_headers

      panel = Nokogiri::HTML5(response.body).at_css("section[aria-labelledby='tree-alerts']")
      expect(panel.css("a").map { |link| [ link["href"], link.text ] })
        .to eq([ [ "/alerts/#{fire.id}", "Fire Detected" ], [ "/alerts/#{fault.id}", "Firmware Fault" ] ])
      expect(response.body).not_to include("/alerts/#{closed.id}")
    end

    it "keeps quiet about alerts when none is active" do
      get "/trees/#{own_tree.id}", headers: html_headers

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("tree-alerts")
    end

    it "renders HTML for show" do
      get "/trees/#{own_tree.id}", headers: html_headers
      expect(response).to have_http_status(:ok)
      expect(response.content_type).to include("text/html")
    end
  end
end
