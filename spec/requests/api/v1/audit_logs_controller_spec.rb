# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V1::AuditLogsController, type: :request do
  let(:organization) { create(:organization) }
  let(:other_organization) { create(:organization) }
  let(:admin_user) { create(:user, :admin, organization: organization) }
  let(:regular_user) { create(:user, organization: organization) }
  let(:other_admin) { create(:user, :admin, organization: other_organization) }
  let(:admin_token) { admin_user.generate_token_for(:api_access) }
  let(:regular_token) { regular_user.generate_token_for(:api_access) }
  let(:admin_headers) { { "Authorization" => "Bearer #{admin_token}" } }
  let(:regular_headers) { { "Authorization" => "Bearer #{regular_token}" } }

  let!(:own_log) { create(:audit_log, user: admin_user, organization: organization) }
  let!(:other_log) { create(:audit_log, user: other_admin, organization: other_organization) }

  # [UI.22] Профіль перенесеної людини старій організації вже 404, тож сам номер не каже, хто пішов.
  describe "a row about a person" do
    let(:html_headers) { admin_headers.merge("Accept" => "text/html") }

    def row_about(person) = create(:audit_log, user: admin_user, organization: organization, auditable: person)

    it "names those who left, without a query per row and without the address of one who has no name" do
      named = Array.new(2) { |n| create(:user, first_name: "Оксана", last_name: "Лісова#{n}", organization: other_organization) }
      nameless = create(:user, first_name: nil, last_name: nil, organization: other_organization)
      [ *named, nameless ].each { row_about(_1) }

      get "/audit_logs", headers: html_headers

      expect(response.body).to include("User ##{named[0].id} · Оксана Лісова0", "User ##{named[1].id} · Оксана Лісова1", "User ##{nameless.id}")
      expect(response.body).not_to include(nameless.email_address)
    end

    # Стертого з консолі користувача рядок пережив: зовнішнього ключа в поліморфного звʼязку немає.
    it "keeps the number of one who is no longer in the base, on the list and on the page" do
      gone = create(:user, organization: other_organization)
      row = row_about(gone)
      gone.delete

      [ "/audit_logs", "/audit_logs/#{row.id}" ].each do |path|
        get path, headers: html_headers

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(gone.id.to_s)
      end
    end

    it "names the person on the page of the row too" do
      row = row_about(create(:user, first_name: "Оксана", last_name: "Лісова", organization: other_organization))

      get "/audit_logs/#{row.id}", headers: html_headers

      expect(response.body).to include("Оксана Лісова")
    end
  end

  # [SEC.25 Ф2] `organization_id: nil` в audit_logs — не «запис без організації», а
  # окремий СИСТЕМНИЙ ланцюг (org-less дії, зокрема зміни SystemParameter). Доти
  # super_admin бачив саме його — випадково, бо його власний organization_id теж nil.
  # Під acting-org він дістав би id організації й тихо втратив би governance-журнал,
  # і жоден тест не почервонів би: Pundit тут не викликається (скоуп ручний), а власна
  # політика була мертвим кодом і знята ⚖️ 2026-07-31. Саме тому цей describe і є
  # єдиним сторожем системного ланцюга.
  describe "системний ланцюг (organization_id: nil)" do
    let!(:system_log) { create(:audit_log, user: admin_user, organization: nil) }
    let(:super_admin) { create(:user, :super_admin, organization: organization) }
    let(:super_headers) { { "Authorization" => "Bearer #{super_admin.generate_token_for(:api_access)}" } }

    it "видно super_admin разом із журналом його acting-організації" do
      get "/audit_logs", headers: super_headers, as: :json

      ids = response.parsed_body["data"].map { |l| l["id"] }
      expect(ids).to include(system_log.id, own_log.id)
      expect(ids).not_to include(other_log.id)
    end

    it "НЕ видно звичайному адміністраторові організації" do
      get "/audit_logs", headers: admin_headers, as: :json

      ids = response.parsed_body["data"].map { |l| l["id"] }
      expect(ids).to include(own_log.id)
      expect(ids).not_to include(system_log.id)
    end

    # 🔴 [ARCH.83] Приклади вище будують super_admin'а З організацією — тобто доводять
    # видимість ланцюга рівно тому, кому він і так був видимий. А обидва СІДЖЕНІ
    # super_admin створюються БЕЗ організації («глобальний системний агент»), і доти
    # `acting_organization!` кидав рядком раніше, ніж `<< nil` дав би їм цей ланцюг:
    # журнал governance-змін був недосяжний своєму єдиному призначеному читачеві.
    context "when the super_admin has not adopted a tenant yet (типовий перший вхід)" do
      it "віддає системний ланцюг, а не 422 «немає організації»" do
        platform_admin = create(:user, :super_admin, organization: nil)
        get "/audit_logs",
            headers: { "Authorization" => "Bearer #{platform_admin.generate_token_for(:api_access)}" },
            as: :json

        expect(response).to have_http_status(:ok)
        ids = response.parsed_body["data"].map { |l| l["id"] }
        expect(ids).to include(system_log.id)
        # ⊥ Тенантні журнали лишаються за межею: платформений контекст не є
        # «бачу все», він є «бачу те, що не належить нікому».
        expect(ids).not_to include(own_log.id, other_log.id)
      end
    end

    # ⊥ Контрприклад до попереднього: без ролі super_admin відсутність організації
    # не відкриває нічого. `AuditLog.none` тут ВИМІР (читабельних рядків нуль), а не
    # дефолт на місці невиміряного — межа з [ARCH.84] проходить саме тут.
    it "адміністраторові без організації віддає порожньо, а не системний ланцюг" do
      orphan = create(:user, :admin, organization: nil)
      get "/audit_logs", headers: { "Authorization" => "Bearer #{orphan.generate_token_for(:api_access)}" }, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["data"]).to be_empty
    end
  end

  describe "GET /audit_logs" do
    it "returns only audit logs belonging to the user's organization" do
      get "/audit_logs", headers: admin_headers, as: :json
      expect(response).to have_http_status(:ok)

      ids = response.parsed_body["data"].map { |l| l["id"] }
      expect(ids).to include(own_log.id)
      expect(ids).not_to include(other_log.id)
    end

    it "returns 403 for non-admin users" do
      get "/audit_logs", headers: regular_headers, as: :json
      expect(response).to have_http_status(:forbidden)
    end
  end

  # ⚖️ [SEC.36, founder 2026-11-04, «(c)»] JSONB `metadata` цілим — лише на показі запису
  # (форензика); список віддає тільки `to`, який читає його HTML. Обидві половини в одному
  # прикладі: поодинці кожна зелена при зламаній парі.
  describe "metadata: список ⊥ показ" do
    let!(:rich_log) do
      create(:audit_log, user: admin_user, organization: organization,
                         metadata: { "from" => "active", "to" => "cancelled", "operator_id" => 7 })
    end

    it "віддає в списку лише `to`, а на показі — увесь блоб" do
      get "/audit_logs", headers: admin_headers, as: :json
      row = response.parsed_body["data"].find { |l| l["id"] == rich_log.id }
      expect(row["metadata"]).to eq("to" => "cancelled")

      get "/audit_logs/#{rich_log.id}", headers: admin_headers, as: :json
      expect(response.parsed_body["metadata"]).to include("from" => "active", "to" => "cancelled", "operator_id" => 7)
    end
  end

  describe "GET /audit_logs/:id" do
    it "returns a specific audit log from the user's organization" do
      get "/audit_logs/#{own_log.id}", headers: admin_headers, as: :json
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["id"]).to eq(own_log.id)
    end

    it "returns 404 for an audit log from another organization" do
      get "/audit_logs/#{other_log.id}", headers: admin_headers, as: :json
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "GET /audit_logs with filtering" do
    it "filters by action_type" do
      get "/audit_logs", params: { action_type: own_log.action }, headers: admin_headers, as: :json
      expect(response).to have_http_status(:ok)

      data = response.parsed_body["data"]
      expect(data).to be_an(Array)
    end

    it "filters by user_id" do
      get "/audit_logs", params: { user_id: admin_user.id }, headers: admin_headers, as: :json
      expect(response).to have_http_status(:ok)

      data = response.parsed_body["data"]
      expect(data).to be_an(Array)
    end

    it "returns empty results for non-matching action_type filter" do
      get "/audit_logs", params: { action_type: "nonexistent_action" }, headers: admin_headers, as: :json
      expect(response).to have_http_status(:ok)

      data = response.parsed_body["data"]
      expect(data).to be_an(Array)
    end
  end

  describe "GET /audit_logs with pagination" do
    # 🔴 [TEST.12 вісь D] Усі три доти міряли `:ok`, тобто ПАРА «нижня межа» +
    # «верхня межа» не розрізняла «затискач працює» від «затискача немає взагалі» —
    # обидва входи віддають 200 у будь-якому разі. Затиснуте значення спостережне
    # прямо у відповіді (`pagy_metadata` несе `limit:`), тож пін на нього і є
    # найдешевшим чесним виміром — без нього потрібен був би 101 запис у фікстурі.
    it "respects custom limit parameter" do
      get "/audit_logs", params: { limit: 1 }, headers: admin_headers, as: :json
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["pagy"]["limit"]).to eq(1)
    end

    it "falls back to the default when limit is not a positive number" do
      limits = Prosopite.pause do
        [ "limit=0", "limit=-5", "limit=abc", "limit[]=5" ].map do |query|
          get "/audit_logs?#{query}", headers: admin_headers.merge("Accept" => "application/json")
          response.parsed_body.dig("pagy", "limit")
        end
      end

      expect(limits).to all(eq(50))
    end

    it "clamps limit to maximum of 100" do
      get "/audit_logs", params: { limit: 999 }, headers: admin_headers, as: :json
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["pagy"]["limit"]).to eq(100)
    end
  end

  describe "authentication" do
    it "returns 401 without authentication" do
      get "/audit_logs", as: :json
      expect(response).to have_http_status(:unauthorized)
    end
  end

  context "with format.html responses" do
    let(:html_headers) do
      { "Authorization" => "Bearer #{admin_token}", "Accept" => "text/html" }
    end

    it "renders HTML for index" do
      get "/audit_logs", headers: html_headers
      expect(response).to have_http_status(:ok)
      expect(response.content_type).to include("text/html")
    end

    # [UI.7] `limit` не фільтр, але від нього залежить, що таке друга сторінка: з дефолтними
    # 50 замість 1 посилання повело б повз усі рядки між ними.
    it "посилання сторінки несе і фільтр, і розмір сторінки" do
      create(:audit_log, user: admin_user, organization: organization)

      get "/audit_logs", params: { user_id: admin_user.id, limit: 1 }, headers: html_headers

      expect(Nokogiri::HTML(response.body).at_css("a[rel=next]")["href"])
        .to eq("/audit_logs?limit=1&page=2&user_id=#{admin_user.id}")
    end

    it "масив замість користувача не звужує журнал і не каже, що звузив" do
      colleague_log = create(:audit_log, user: create(:user, organization: organization), organization: organization)

      get "/audit_logs?user_id[]=#{admin_user.id}", headers: html_headers

      expect(response.body).to include("/audit_logs/#{own_log.id}", "/audit_logs/#{colleague_log.id}")
      expect(response.body).not_to include(I18n.t("ui.filter_notice.filtered"))
    end

    it "renders HTML for show" do
      get "/audit_logs/#{own_log.id}", headers: html_headers
      expect(response).to have_http_status(:ok)
      expect(response.content_type).to include("text/html")
    end
  end
end
