# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V1::UsersController, type: :request do
  let(:organization) { create(:organization) }
  let(:admin) { create(:user, :admin, organization: organization) }
  let(:subscriber) { create(:user, :subscriber, organization: organization) }
  let(:admin_token) { admin.generate_token_for(:api_access) }
  let(:subscriber_token) { subscriber.generate_token_for(:api_access) }
  let(:admin_headers) { { "Authorization" => "Bearer #{admin_token}" } }
  let(:subscriber_headers) { { "Authorization" => "Bearer #{subscriber_token}" } }

  describe "GET /users" do
    let!(:extra_user) { create(:user, :forester, organization: organization) }

    context "when as JSON" do
      it "returns org users for admin" do
        get "/users", headers: admin_headers, as: :json
        expect(response).to have_http_status(:ok)

        body = response.parsed_body
        expect(body).to have_key("data")
        expect(body).to have_key("pagy")

        ids = body["data"].map { |u| u["id"] }
        expect(ids).to include(admin.id, extra_user.id)
      end

      it "includes pagination metadata" do
        get "/users", headers: admin_headers, as: :json
        expect(response).to have_http_status(:ok)

        meta = response.parsed_body["pagy"]
        expect(meta).to include("page", "limit", "count", "pages")
      end
    end

    context "when as HTML" do
      # 🔴 Цей приклад ІСНУВАВ і був зелений усі ті роки, поки «View logs» стояв
      # `href: "#"`: мертвий лінк сторінку не ламає, тож 200 був чесний. Пін на
      # СТАТУС не є піном на вміст — саме тому ціль дії потребує окремого
      # твердження ([UI.7], `04_06 §A.2` правило 10а).
      it "renders the dashboard page" do
        get "/users", headers: admin_headers
        expect(response).to have_http_status(:ok)
      end

      it "points the audit link at that user's own slice of the log" do
        get "/users", headers: admin_headers.merge("Accept" => "text/html")

        expect(response.body).to include(audit_logs_path(user_id: extra_user.id))
        expect(response.body).not_to include('href="#"')
      end

      # Імен модель не вимагає, а стирання акаунта їх знімає: рядок без імені й без адреси адмін не впізнає.
      it "identifies a crew member without a name by the address, in the row and for a screen reader" do
        extra_user.update!(first_name: nil, last_name: nil)

        get "/users", headers: admin_headers.merge("Accept" => "text/html")

        row = Nokogiri::HTML5(response.body).css("tbody tr").find { |tr| tr.to_s.include?("user_id=#{extra_user.id}") }
        expect(row.at_css("td").text).to include(extra_user.email_address)
        expect(row.at_css(".sr-only").text).to include(extra_user.email_address)
      end
    end

    it "returns 403 for non-admin users" do
      get "/users", headers: subscriber_headers, as: :json
      expect(response).to have_http_status(:forbidden)
    end

    it "returns 401 without authentication" do
      get "/users", as: :json
      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "GET /users/:id" do
    let!(:extra_user) { create(:user, :forester, organization: organization) }

    context "when as JSON" do
      it "returns a specific user from the same organization" do
        get "/users/#{extra_user.id}", headers: admin_headers, as: :json
        expect(response).to have_http_status(:ok)

        body = response.parsed_body
        expect(body["id"]).to eq(extra_user.id)
        expect(body["first_name"]).to eq(extra_user.first_name)
      end

      # ⚖️ [SEC.18, founder 2026-12-26] Чужий номер із власної організації — як неіснуючий: ні імені, ні натяку, що людина є.
      it "замовникові чужий профіль — 404, власний — є" do
        get "/users/#{admin.id}", headers: subscriber_headers, as: :json
        expect(response).to have_http_status(:not_found)
        expect(response.body).not_to include(admin.first_name)

        get "/users/#{subscriber.id}", headers: subscriber_headers, as: :json
        expect(response.parsed_body["id"]).to eq(subscriber.id)
      end

      it "лісникові профіль колеги відкритий" do
        get "/users/#{admin.id}", headers: { "Authorization" => "Bearer #{extra_user.generate_token_for(:api_access)}" }, as: :json

        expect(response.parsed_body["id"]).to eq(admin.id)
      end
    end

    context "when as HTML" do
      # 🔴 [TEST.12 вісь D, друга група присуду D3] Сторінка несе `@user` із контролера,
      # тож смок на 200 сліпий там само, де сліпа компонентна спека (та рендерить повз
      # маршрутизатор і повз викликача). Пін на email, бо це ЄДИНЕ поле профілю, яке
      # не має `presence`-валідації-двійника й приходить рівно з переданого запису.
      it "друкує профіль ЗАПИТАНОГО користувача" do
        get "/users/#{extra_user.id}", headers: admin_headers

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(extra_user.email_address)
      end

      it "titles the profile of a member without a name by the address" do
        extra_user.update!(first_name: nil, last_name: nil)

        get "/users/#{extra_user.id}", headers: admin_headers

        page = Nokogiri::HTML5(response.body)
        expect(page.at_css("title").text).to include(extra_user.email_address)
        expect(page.at_css("h2").text).to eq(extra_user.email_address)
      end

      # 🔒 [SEC.36, ⚖️ founder 2026-11-04] Пін у ТОЧЦІ ДІЇ: компонентна спека сама передає
      # глядача, тож проводку контролера (`current_user: current_user`) судить лише цей
      # приклад. Та сама людина — `/users/me` ⊥ `/users/:свій_id` ⊥ профіль колеги. Середня
      # половина несуча: там `@user` — ОКРЕМИЙ екземпляр, тож власник бачить панель лише
      # тоді, коли рівність іде за id, а не за тотожністю об'єкта. Посилання на сторінку
      # безпеки маркером бути не може — його ставить сайдбар на кожній сторінці.
      it "показує панель безпеки лише на власному профілі, не на профілі колеги" do
        heading = I18n.t("users.profile.sections.security")

        get "/users/me", headers: subscriber_headers
        expect(response.body).to include(heading)

        get "/users/#{subscriber.id}", headers: subscriber_headers
        expect(response.body).to include(heading)

        get "/users/#{admin.id}", headers: { "Authorization" => "Bearer #{extra_user.generate_token_for(:api_access)}" }
        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include(heading)
      end

      # Людину перенесли з іншої організації: робота в ній — не цього адміністратора, і числа про неї йому не видно.
      it "counts the visits of the person only in the viewer's own forest" do
        Prosopite.pause do
          { create(:organization) => 2, organization => 1 }.each do |home, visits|
            create_list(:maintenance_record, visits, maintainable: create(:tree, cluster: create(:cluster, organization: home)), user: extra_user)
          end
        end

        get "/users/#{extra_user.id}", headers: admin_headers

        label = Nokogiri::HTML5(response.body).css("p").find { |p| p.text == I18n.t("users.profile.activity.records") }
        expect(label.next_element.text).to eq("1")
      end
    end

    # Адміністратором, не замовником: тому чужий номер — 404 і без межі організацій.
    it "returns 404 for a user from another organization" do
      other_org = create(:organization)
      other_user = create(:user, organization: other_org)

      get "/users/#{other_user.id}", headers: admin_headers, as: :json
      expect(response).to have_http_status(:not_found)
    end

    it "returns 401 without authentication" do
      get "/users/#{admin.id}", as: :json
      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "GET /users/me" do
    context "when as JSON" do
      it "returns the current user's profile" do
        get "/users/me", headers: subscriber_headers, as: :json
        expect(response).to have_http_status(:ok)

        body = response.parsed_body
        expect(body["email_address"]).to eq(subscriber.email_address)
      end

      it "works for admin users too" do
        get "/users/me", headers: admin_headers, as: :json
        expect(response).to have_http_status(:ok)

        body = response.parsed_body
        expect(body["email_address"]).to eq(admin.email_address)
      end
    end

    context "when as HTML" do
      # ⊥ Той самий компонент, що в `show`, але ІНША проводка: тут `@user` береться
      # не з `params[:id]`, а з `current_user`. Саме тому пін мусить називати
      # ВЛАСНИКА токена — інакше підміна одного тракту на інший лишилась би зеленою.
      # ⚠️ Другий користувач НЕОБХІДНИЙ, і це не надмірність — перевірено мутацією,
      # що ПРОЙШЛА: з одним записом у БД підміна `@user` на «будь-кого іншого»
      # віддає `nil` і падає на фолбек, тобто пін мовчить на найправдоподібнішій
      # регресії. Розрізняє лише ПАРА «свій ⊥ чужий».
      it "друкує профіль ВЛАСНИКА токена, а не сусіда" do
        stranger = create(:user, :forester, organization: organization)

        get "/users/me", headers: subscriber_headers

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(subscriber.email_address)
        expect(response.body).not_to include(stranger.email_address)
      end
    end

    it "returns 401 without authentication" do
      get "/users/me", as: :json
      expect(response).to have_http_status(:unauthorized)
    end
  end
end
