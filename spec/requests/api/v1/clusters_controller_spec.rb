# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V1::ClustersController, type: :request do
  let(:organization) { create(:organization) }
  let(:other_organization) { create(:organization) }
  let(:user) { create(:user, organization: organization) }
  let(:api_token) { user.generate_token_for(:api_access) }
  let(:headers) { { "Authorization" => "Bearer #{api_token}" } }

  let!(:own_cluster) { create(:cluster, organization: organization) }
  let!(:other_cluster) { create(:cluster, organization: other_organization) }

  describe "GET /clusters" do
    it "returns only clusters belonging to the user's organization" do
      get "/clusters", headers: headers, as: :json
      expect(response).to have_http_status(:ok)

      ids = response.parsed_body["data"].map { |c| c["id"] }
      expect(ids).to include(own_cluster.id)
      expect(ids).not_to include(other_cluster.id)
    end

    it "lists clusters in a stable order, by name" do
      own_cluster.update_columns(name: "Zelenyi sector")
      create(:cluster, organization: organization, name: "Alfa sector")

      # EXISTS на кожен кластер — рішення контролера (індекс), не предмет цього приклада.
      Prosopite.pause { get "/clusters", headers: headers, as: :json }

      expect(response.parsed_body["data"].map { |c| c["name"] }).to eq([ "Alfa sector", "Zelenyi sector" ])
    end

    it "returns pagination metadata" do
      get "/clusters", headers: headers, as: :json
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["pagy"]).to be_present
    end

    # [SEC.36 ⚖️ 2026-11-04] Географія живе у `ClusterBlueprint :index`, не в базі —
    # без `view: :index` у контролері вона зникла б із власного списку мовчки.
    it "carries the cluster geography for the viewer's own organization" do
      get "/clusters", headers: headers, as: :json

      row = response.parsed_body["data"].find { |c| c["id"] == own_cluster.id }
      expect(row.keys).to include("region", "geo_center", "active_threats")
    end

    it "returns 401 without authentication" do
      get "/clusters", as: :json
      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "GET /clusters/:id" do
    it "returns a cluster belonging to the user's organization" do
      get "/clusters/#{own_cluster.id}", headers: headers, as: :json
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["id"]).to eq(own_cluster.id)
    end

    # ⊕ [DOC-T.131 · W1] `net_cluster_emission` [ARCH.103] знято разом із таблицею транзакцій.
    # ⊕ [ARCH.123] Збори договорів (`naas_contracts`) знято разом із договором NaaS.
    it "carries neither contract rows nor the emission" do
      get "/clusters/#{own_cluster.id}", headers: headers, as: :json

      expect(response.parsed_body).not_to have_key("net_cluster_emission")
      expect(response.parsed_body).not_to have_key("naas_contracts")
    end

    it "returns 404 for a cluster from another organization" do
      get "/clusters/#{other_cluster.id}", headers: headers, as: :json
      expect(response).to have_http_status(:not_found)
    end

    it "returns 404 for a non-existent cluster" do
      get "/clusters/999999", headers: headers, as: :json
      expect(response).to have_http_status(:not_found)
    end
  end

  # [SEC.25 Ф2] Перемикання acting-організації пінилось рівно для ОДНОГО ресурсу
  # (`wallets`), тоді як асоціативним скоупом живуть 19 контролерів. Копіювати цей
  # приклад у всі 19 не варто — вони ходять через ОДИН резолвер
  # (`BaseController#resolve_acting_organization`), тож 18 копій стерегли б той самий
  # рядок. Але теза «спільний метод покриває решту» сама потребувала доказу: без
  # жодного другого піна локальний обхід резолвера в одному контролері
  # (`current_user.organization` замість `acting_organization!`) лишив би сюїту
  # зеленою. Цей приклад — той доказ, на ДРУГОМУ ресурсі; далі множити не треба.
  # ⚠️ Cookie-логін тут обовʼязковий: `switch` вимагає сесії й на Bearer віддає 403.
  describe "перемикання acting-організації [SEC.25 Ф2]" do
    let!(:super_admin) { create(:user, :super_admin, organization: organization) }

    # [TEST.16] Ліхтар успіху. Тут він особливо несучий: приклади нижче міряють,
    # ЩО САМЕ бачить super_admin, а анонімний запит теж повертає порожньо —
    # тобто без ліхтаря «не бачить чужого кластера» доводилось би відсутністю
    # сесії, а не скоупом.
    before { sign_in_via_form(super_admin, password: "password12345", as: :json) }

    it "перемикає те, що super_admin реально бачить" do
      get "/clusters", as: :json
      ids = response.parsed_body["data"].map { |c| c["id"] }
      expect(ids).to include(own_cluster.id)
      expect(ids).not_to include(other_cluster.id)

      post "/organizations/#{other_organization.id}/switch", as: :json
      expect(response).to have_http_status(:ok)

      get "/clusters", as: :json
      ids = response.parsed_body["data"].map { |c| c["id"] }
      expect(ids).to include(other_cluster.id)
      expect(ids).not_to include(own_cluster.id)
    end
  end

  context "with format.html responses" do
    let(:html_headers) do
      { "Authorization" => "Bearer #{api_token}", "Accept" => "text/html" }
    end

    it "renders HTML for index" do
      get "/clusters", headers: html_headers
      expect(response).to have_http_status(:ok)
      expect(response.content_type).to include("text/html")
    end

    it "renders HTML for show" do
      get "/clusters/#{own_cluster.id}", headers: html_headers
      expect(response).to have_http_status(:ok)
      expect(response.content_type).to include("text/html")
    end

    # Німій від народження техніці тривоги не буде ніколи: обидва сторожі відкидають `last_seen_at NULL`. Тож «тривог
    # немає» про сектор, якого не чути, — не вирок, а мовчання.
    describe "the verdict on a sector nobody can hear" do
      let(:verdicts) { [ "/clusters", "/clusters/#{own_cluster.id}" ].map { |path| verdict_on(path) } }

      def verdict_on(path)
        get path, headers: html_headers
        Nokogiri::HTML5(response.body).at_css("main").text
      end

      it "says there is no signal instead of calling the sector normal" do
        create(:tree, cluster: own_cluster, last_seen_at: nil)
        create(:gateway, cluster: own_cluster, last_seen_at: nil)

        expect(verdicts).to all(include("No signal"))
        expect(verdicts.join).not_to match(/nominal|no critical threats/i)
      end

      it "says only what was checked about a sector that speaks" do
        create(:tree, cluster: own_cluster, last_seen_at: 1.hour.ago)

        expect(verdicts).to all(include("No critical threats"))
        expect(verdicts.join).not_to include("No signal")
      end
    end

    it "keeps a fire that recurred in an old alert among the five latest" do
      create(:ews_alert, :fire_recurred, cluster: own_cluster, created_at: 40.days.ago)
      create_list(:ews_alert, 5, cluster: own_cluster, tree: nil, created_at: 2.days.ago)

      get "/clusters/#{own_cluster.id}", headers: html_headers

      rows = Nokogiri::HTML5(response.body).css("#alerts_list > div").map(&:text)
      expect(rows.size).to eq(5)
      expect(rows.first).to include("Fire Detected")
    end

    # Стеля за самим часом ховала пожежу за пʼятьма дрібними збоями: шапка казала «загрозу виявлено», а знайти її
    # звідси було ніяк.
    it "keeps an older fire above newer small faults, names the cut and leads to every alert of the sector" do
      fire = create(:ews_alert, :fire, cluster: own_cluster, tree: nil, created_at: 3.hours.ago)
      faults = create_list(:ews_alert, 5, cluster: own_cluster, tree: nil, severity: :low, alert_type: :firmware_fault)

      get "/clusters/#{own_cluster.id}", headers: html_headers

      panel = Nokogiri::HTML5(response.body).at_css("#alerts_list").parent
      expect(panel.css("#alerts_list > div").map { |row| row["id"] })
        .to eq([ fire, *faults.last(4).reverse ].map { |alert| "ews_alert_#{alert.id}" })
      expect(panel.css("#alerts_list a").map { |link| link["href"] }).to include("/alerts/#{fire.id}")
      expect(panel.text).to include("5 of 6 shown")
      expect(panel.css("a").map { |link| link["href"] }).to include("/alerts?cluster_id=#{own_cluster.id}")
    end

    it "counts every Queen of the sector, not only those the table has room for" do
      Prosopite.pause { create_list(:gateway, 51, cluster: own_cluster) }

      get "/clusters/#{own_cluster.id}", headers: html_headers

      page = Nokogiri::HTML5(response.body)
      expect(page.css("p").find { |label| label.text == "Queen Gateways" }.next_element.text).to eq("51")
      expect(page.text).to include("50 of 51 shown")
    end

    # 🔴 [ARCH.84] Проводка пари покриття доводиться ЛИШЕ тут: компонентна спека
    # рендерить повз маршрутизатор І повз викликача, тож вона однаково зелена і
    # тоді, коли контролер узагалі не шукає інсайту (`04_06 §B.2` BP #14).
    # Приклад вище тримає ДРУГУ половину — інсайту немає, `&.` іде в `nil`, і
    # сторінка мовчить про покриття; разом вони пінять обидві гілки.
    it "wires the coverage of the day's cluster insight into the rendered page" do
      own_cluster.update_column(:health_index, 0.87)
      create(:ai_insight, analyzable: own_cluster, insight_type: :daily_health_summary,
                          target_date: AiInsight.reporting_date, stress_index: 0.13,
                          reasoning: { "measured_trees" => 1, "total_trees" => 5 })

      get "/clusters/#{own_cluster.id}", headers: html_headers

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("ui.measurement.coverage", measured: 1, total: 5))
    end

    # Доба змінюється опівночі UTC, а колонку перепише лише нічний прохід: доти число — вчорашнє, і без підпису 90 %,
    # виміряні на одному дереві з пʼяти, читались би як повний вимір (за Києвом — уночі, на сході США — ввечері).
    it "keeps the coverage under the health it belongs to until the nightly pass rewrites both" do
      own_cluster.update_column(:health_index, 0.9)
      create(:ai_insight, analyzable: own_cluster, insight_type: :daily_health_summary, target_date: Date.new(2026, 12, 22),
                          stress_index: 0.1, reasoning: { "measured_trees" => 1, "total_trees" => 5 })

      travel_to(Time.utc(2026, 12, 24, 0, 30)) { get "/clusters/#{own_cluster.id}", headers: html_headers }

      expect(response.body).to include("90%")
      expect(response.body).to include(I18n.t("ui.measurement.coverage", measured: 1, total: 5))
    end
  end
end
