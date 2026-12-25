# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V1::SessionsController, type: :request do
  let(:organization) { create(:organization) }
  let(:user) { create(:user, organization: organization, password: "password12345") }

  describe "POST /login" do
    # 🔴 [I18N.3] Межа ЗМІНИ АКТОРА — єдине місце, де локаль ЗАПИСУ й локаль
    # РЕНДЕРУ розходяться. `POST /login` іде під `skip_before_action
    # :authenticate_user!`, тож на момент запису flash акаунт-щабель резолвера
    # порожній за побудовою: вітання пишеться мовою браузера, а наступна сторінка
    # вже рендериться мовою АКАУНТУ. Людина з `users.locale = "lv"` без cookie й
    # з `Accept-Language: en` діставала латиську сторінку з англійським вітанням.
    # ⚠️ Пін дивиться на ТЕКСТ у flash, а не на статус: розходження мов — єдина
    # спостережна відмінність, і на статус воно не впливає ніяк.
    it "writes the greeting in the locale the NEXT page will render in" do
      user.update!(locale: "lv")

      post "/login",
           params: { email: user.email_address, password: "password12345" },
           headers: { "HTTP_ACCEPT_LANGUAGE" => "en" }

      expect(flash[:success]).to eq(I18n.t("flash.sessions.neural_link_established", locale: :lv))
      expect(flash[:success]).not_to eq(I18n.t("flash.sessions.neural_link_established", locale: :en))
    end

    # Дзеркало на ВИХОДІ: там актор ЗНИКАЄ, тож прощання не сміє їхати мовою
    # акаунта, якого на наступній сторінці вже немає — інакше та сама розбіжність
    # приїжджає з протилежного боку (сторінка логіну мовою браузера, прощання
    # мовою щойно знятого акаунта).
    it "writes the farewell without the account tier the logout has just removed" do
      user.update!(locale: "lv")
      post "/login", params: { email: user.email_address, password: "password12345" },
                     headers: { "HTTP_ACCEPT_LANGUAGE" => "en" }

      delete "/logout", headers: { "HTTP_ACCEPT_LANGUAGE" => "en" }

      expect(flash[:success]).to eq(I18n.t("flash.sessions.neural_link_severed", locale: :en))
    end

    it "authenticates with valid credentials" do
      post "/login", params: { email: user.email_address, password: "password12345" }, as: :json

      expect(response).to have_http_status(:created)
      expect(response.parsed_body["token"]).to be_present
    end

    it "returns unauthorized with invalid credentials" do
      post "/login", params: { email: user.email_address, password: "wrong_password" }, as: :json

      expect(response).to have_http_status(:unauthorized)
    end

    # Обидві гілки однієї невдачі мусять нести ОДИН текст. Раніше JSON віддавав
    # `flash.sessions.invalid_credentials`, а HTML — окремий сирий літерал
    # «Access Denied: Invalid Credentials.», тобто повідомлення розходились і
    # лише одне з них перекладалось. Спека дивилась тільки на статус JSON-гілки,
    # тому й не бачила цього.
    # Час відповіді — теж відповідь: хеш, порахований лише для наявної пошти, видає її.
    it "hashes the password for an unknown address too" do
      decoy = User.decoy_digest # до шпигуна: перший виклик сам створює хеш
      allow(Argon2id::Password).to receive(:new).and_call_original

      post login_path, params: { email: "nobody@example.com", password: "password12345" }, as: :json

      expect(response).to have_http_status(:unauthorized)
      expect(Argon2id::Password).to have_received(:new).with(decoy).once
    end

    it "renders the same localized failure message on both the JSON and HTML branches" do
      expected = I18n.t("flash.sessions.invalid_credentials")

      post "/login", params: { email: user.email_address, password: "wrong_password" }, as: :json
      expect(response.parsed_body["error"]).to eq(expected)

      post "/login",
           params: { email: user.email_address, password: "wrong_password" },
           headers: { "Accept" => "text/html" }

      expect(response).to have_http_status(:unauthorized)
      expect(response.body).to include(expected)
      expect(response.body).not_to include("Access Denied")
    end

    # [SEC.16] Планшет спільний, і другий лісник входить поверх першого, не натиснувши «Вийти». Для першого це такий самий
    # кінець входу: інакше скопійований cookie відчиняв би далі, а відкриті вкладки тягли б його стрічку.
    describe "over a live login in the same browser" do
      let(:next_forester) { create(:user, organization: organization, password: "password12345") }
      let(:cookie_name) { Rails.application.config.session_options[:key] }

      before { sign_in_via_form(user, password: "password12345") }

      def reopen_with(copied)
        cookies[cookie_name] = copied
        get "/account_security"
      end

      it "ends the previous login" do
        copied = cookies[cookie_name]

        sign_in_via_form(next_forester, password: "password12345")

        reopen_with(copied)
        expect(response).to have_http_status(:unauthorized)
      end

      # Після пароля браузер уже втратив вказівник на попередній вхід, тож на другому факторі завершувати було б нікому.
      it "ends it already at the password when a second factor is still due" do
        next_forester.update!(otp_secret: ROTP::Base32.random, otp_required_for_login: true)
        copied = cookies[cookie_name]

        post "/login", params: { email: next_forester.email_address, password: "password12345" }

        expect(response).to redirect_to("/login/mfa")
        reopen_with(copied)
        expect(response).to have_http_status(:unauthorized)
      end

      it "replaces the row of a person who signs in again instead of piling up another" do
        expect { sign_in_via_form(user, password: "password12345") }.not_to change(user.sessions, :count)
      end

      it "leaves it alone when the password is wrong" do
        post "/login", params: { email: next_forester.email_address, password: "wrong" }

        get "/account_security"
        expect(response).to have_http_status(:ok)
      end
    end
  end

  describe "DELETE /logout" do
    context "with a browser login" do
      before { sign_in_via_form(user, password: "password12345") }

      it "answers a JSON client with a message" do
        delete "/logout", as: :json

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["message"]).to be_present
      end

      # 🔴 Вихід приходить `button_to`-ом (DELETE), а `fetch` зберігає метод на 301/302 — тобто на 302 браузер
      # перевидавав би DELETE на `/login`, де є лише GET, уже ПІСЛЯ того, як вхід знято. [UI.7]
      it "redirects the browser to the login page with 303 See Other, not 302" do
        delete "/logout"

        expect(response).to have_http_status(:see_other)
        expect(response).to redirect_to(login_path)
      end

      # [SEC.16] Вихід СИМЕТРИЧНИЙ входу: `establish_session` робить `reset_session` проти session-fixation. Знятий сам
      # лише вказівник на вхід лишив би на спільному пристрої організацію попереднього оператора.
      it "clears the WHOLE session, not just the login pointer" do
        expect(session[:ps]).to be_present

        delete "/logout"

        expect(session[:login_id]).to be_nil
        expect(session[:ps]).to be_nil
        expect(session[:acting_org_id]).to be_nil
      end

      it "ends this login and leaves a newer one on another device alone" do
        own = user.sessions.sole
        phone = user.sessions.create!(ip_address: "10.0.0.2", user_agent: "Phone/1.0")

        delete "/logout"

        expect(user.sessions.reload).to eq([ phone ])
        expect(Session.exists?(own.id)).to be(false)
      end

      # Cookie лишається в того, хто його скопіював, тож вихід мусить діяти на сервері.
      it "makes a cookie copied before the logout useless" do
        copied = cookies[Rails.application.config.session_options[:key]]

        delete "/logout"
        cookies[Rails.application.config.session_options[:key]] = copied
        get "/account_security"

        expect(response).to have_http_status(:unauthorized)
      end
    end

    # Токен гасне зі зміною пароля, не з виходом, — тож «успішно» було б неправдою про токен, який і далі відчиняє.
    it "refuses a Bearer client instead of claiming a logout it cannot do" do
      headers = { "Authorization" => "Bearer #{user.generate_token_for(:api_access)}" }

      delete "/logout", headers: headers, as: :json
      expect(response).to have_http_status(:forbidden)

      get "/users/me", headers: headers, as: :json
      expect(response).to have_http_status(:ok)
    end

    it "returns 401 without authentication" do
      delete "/logout", as: :json

      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "signed_in? helper" do
    def json_headers
      { "Accept" => "application/json" }
    end

    def auth_headers
      json_headers.merge("Authorization" => "Bearer #{user.generate_token_for(:api_access)}")
    end

    # 🔴 Обидва приклади доти ходили через HTTP і читали статус — а `signed_in?`
    # на тому шляху не викликається ЖОДНОГО разу: рішення про 401 ухвалює
    # `authenticate_user!`, який від цього хелпера не залежить. Тобто повністю
    # інвертований `signed_in?` лишав би блок зеленим. Тому виклик прямий.
    it "returns true when user is authenticated" do
      controller = described_class.new
      allow(controller).to receive(:current_user).and_return(user)

      expect(controller.send(:signed_in?)).to be(true)
    end

    it "returns false when user is not authenticated" do
      controller = described_class.new
      allow(controller).to receive(:current_user).and_return(nil)

      expect(controller.send(:signed_in?)).to be(false)
    end
  end

  describe "GET /login (HTML format)" do
    it "renders the login page" do
      get "/login", headers: { "Accept" => "text/html" }
      expect(response).to have_http_status(:ok)
    end
  end

  describe "POST /login (HTML format)" do
    # 🔴 [UI.7] Пара з логаутом нижче/вище — ДВІЙНИК: обидва приклади твердили лише
    # «якийсь 3xx», тоді як цілі протилежні (`dashboard_index_path` при вході ⊥
    # `login_path` при виході). Контролер, що після успішного входу веде назад на форму
    # логіну, лишався б зеленим — і це рівно та поведінка, яку користувач читає як
    # «пароль не підійшов».
    it "redirects a successful HTML login to the dashboard" do
      post "/login",
        params: { email: user.email_address, password: "password12345" },
        headers: { "Accept" => "text/html" }

      expect(response).to redirect_to(dashboard_index_path)
    end

    # ⚠️ [TEST.10] Доти цей приклад приймав і 401, і 500 — з підставою «Phlex may
    # not fully render in test env», яку вимір спростував: шлях стабільно віддає
    # 401 з HTML. Сюди ж зведено дубль, що жив окремим `describe` нижче: обидва
    # міряли ТОЙ САМИЙ POST, тож дім лишається один — поруч із успішним входом.
    it "рендерить сторінку входу НА МІСЦІ зі збереженим 401" do
      post "/login",
        params: { email: user.email_address, password: "wrong_password" },
        headers: { "Accept" => "text/html" }

      expect(response).to have_http_status(:unauthorized)
      expect(response.media_type).to eq("text/html")
      expect(response.body).to include("<html")
      expect(response.body).to include(I18n.t("flash.sessions.invalid_credentials"))
    end
  end

  describe "rate limit" do
    it "returns 429 after exceeding login rate limit" do
      Prosopite.pause if defined?(Prosopite)
      6.times do
        post "/login", params: { email: user.email_address, password: "wrong" }, as: :json
      end

      expect(response).to have_http_status(:too_many_requests)
    ensure
      Prosopite.resume if defined?(Prosopite)
    end

    # 🔴 [SEC.25] Пін на ФОРМУ, не на статус: статус 429 віддавала й зламана версія,
    # тож пін на нього лишався б зеленим. Червоніє саме `media_type` — без
    # `respond_to` браузер діставав сирий JSON-блоб на сторінці входу.
    it "браузерові віддає сторінку входу з поясненням, а не JSON-блоб" do
      Prosopite.pause if defined?(Prosopite)
      6.times do
        post "/login",
          params: { email: user.email_address, password: "wrong" },
          headers: { "Accept" => "text/html" }
      end

      expect(response).to have_http_status(:too_many_requests)
      expect(response.media_type).to eq("text/html")
      expect(response.body).to include(I18n.t("flash.sessions.rate_limited"))
    ensure
      Prosopite.resume if defined?(Prosopite)
    end

    # 🔴 [SEC.32] Ліміт боронить обліковий запис, тож він у ключі: контора за одним NAT ділить адресу з людьми, які
    # паролі знають. Мережа поруч із ним — щоб лічильник людини не вичерпали чужі.
    describe "за парою «обліковий запис + мережа»" do
      before { Prosopite.pause if defined?(Prosopite) }
      after { Prosopite.resume if defined?(Prosopite) }

      def try_login(from, email: user.email_address, password: "wrong")
        post "/login", params: { email: email, password: password }, headers: { "REMOTE_ADDR" => from }
      end

      it "спиняє перебір, що міняє адресу всередині однієї IPv6-мережі" do
        6.times { |i| try_login("2001:db8:1:2::#{i + 1}") }

        expect(response).to have_http_status(:too_many_requests)
      end

      # Стеля на запис з усіх мереж разом була б важелем у чужих руках: кілька мереж — це один орендований сервер, а
      # тримати нею людину за дверима міг би кожен, хто знає її пошту.
      it "не дає чужим мережам замкнути людину" do
        40.times { |i| try_login("198.51.100.#{i + 1}") }

        expect(try_login("203.0.113.9", password: "password12345")).to eq(302)
      end

      it "впускає десятьох людей з однієї адреси за хвилину" do
        people = create_list(:user, 10, organization: organization, password: "password12345")

        codes = people.map { |person| try_login("203.0.113.9", email: person.email_address, password: "password12345") }

        expect(codes).to all(eq(302))
      end

      # Масив у параметрі знаходив той самий запис, а лічильнику щоразу показував новий ключ.
      it "не дає обійти лічильник іншим записом тієї самої пошти" do
        5.times { try_login("203.0.113.10") }
        try_login("203.0.113.10", email: " #{user.email_address.upcase} ")
        expect(response).to have_http_status(:too_many_requests)

        try_login("203.0.113.11", email: [ user.email_address, "шум" ], password: "password12345")
        expect(response).to have_http_status(:unauthorized)
      end
    end
  end
end
