# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Rack::Attack", type: :request do
  # Reset Rack::Attack state between examples so throttle counters and
  # Fail2Ban bans don't leak across tests.
  before do
    # Freeze time so the throttle period-window key (Time.now / period) stays
    # constant across the multi-request loops below. In a slow full-suite run the
    # 300+ requests can straddle a 5-min wall-clock boundary → the counter splits
    # across two windows → 301st request not throttled (flaky 200 instead of 429).
    # Isolated runs are fast enough to stay in one window, hence pass-in-isolation.
    freeze_time

    Rack::Attack.cache.store.clear
    Rack::Attack.reset!

    # Disable N+1 detection — these tests deliberately repeat requests to
    # exercise middleware counters, not to test ActiveRecord query patterns.
    Prosopite.pause if defined?(Prosopite)
  end

  after do
    travel_back
    Prosopite.resume if defined?(Prosopite)
  end

  def session_cookie = cookies.get_cookie(Rails.application.config.session_options[:key]).raw

  def sign_in_from(address, user = create(:user, password: "password12345", organization: create(:organization)))
    post "/login", params: { email: user.email_address, password: "password12345" }, headers: { "REMOTE_ADDR" => address }
    expect(response).to have_http_status(:redirect)
    user
  end

  # -----------------------------------------------------------------------
  # SAFELIST
  # -----------------------------------------------------------------------
  describe "safelist" do
    # 🔴 Доти цей приклад ганяв 301 запит на `/up` — шлях, ВИВЕДЕНИЙ із throttle
    # НЕЗАЛЕЖНО від IP (це доводить сусід нижче з не-safelisted адреси), тож
    # safelist у ньому не брав участі й приклад лишався зеленим навіть із
    # повністю знятим правилом. Приватну мережу доводить поведінкою приклад про `/ready` нижче.
    it "exempts loopback from every Rack::Attack throttle" do
      loopback = Rack::Attack::Request.new(Rack::MockRequest.env_for("/login", "REMOTE_ADDR" => "127.0.0.1"))
      foreign  = Rack::Attack::Request.new(Rack::MockRequest.env_for("/login", "REMOTE_ADDR" => "1.2.3.4"))

      expect(Rack::Attack.safelists["allow-localhost"].matched_by?(loopback)).to be(true)
      expect(Rack::Attack.safelists["allow-localhost"].matched_by?(foreign)).to be(false)
    end

    # Повз Cloudflare найдальшу адресу ланцюга пише сам відвідувач, і сканер шле там що завгодно.
    it "answers a request whose X-Forwarded-For holds no address" do
      get "/up", headers: { "X-Forwarded-For" => "${jndi:ldap://x}, 10.0.0.2, 172.18.0.3" }

      expect(response).to have_http_status(:ok)
    end

    # ✅ [SEC.32] ПРИСУД founder 2026-08-14: обмежувачі лишаються ДВОМА
    # незалежними політиками, і safelist свідомо НЕ поширюється на
    # контролерний ліміт.
    #
    # Підстава — різні предмети, а не забутий дріт. Rack::Attack захищає
    # EDGE від ОБСЯГУ (скани, DoS), і там «внутрішня адреса» є осмисленим
    # винятком. Контролерний `rate_limit` захищає КОНКРЕТНИЙ обліковий запис
    # від перебору пароля — а внутрішній брутфорс є таким самим брутфорсом,
    # тож loopback тут виняткам не підлягає: скомпрометований внутрішній хост
    # це рівно той сценарій, проти якого ліміт і стоїть.
    #
    # 🔴 Пін існує, щоб «уніфікувати два лімітери» не сталось МОВЧКИ: у Rails
    # `rate_limit` є `by:`-лямбда, тобто технічно спільний safelist за один
    # рядок — і саме тому рішення потребує носія, а не коментаря.
    it "лишає auth-ліміт чинним для loopback — це присуд, а не недогляд" do
      expect(Api::V1::SessionsController.new).to respond_to(:create)

      loopback = Rack::Attack::Request.new(Rack::MockRequest.env_for("/login", "REMOTE_ADDR" => "127.0.0.1"))
      expect(Rack::Attack.safelists["allow-localhost"].matched_by?(loopback)).to be(true)

      # Контролерний лімітер не консультується з edge-шаром узагалі: у ньому
      # немає жодного посилання на Rack::Attack — саме це й робить дві
      # політики незалежними.
      %w[sessions_controller passwords_controller].each do |controller|
        source = Rails.root.join("app/controllers/api/v1/#{controller}.rb").read
        expect(source).to include("rate_limit"), "#{controller}: контролерний ліміт зник"
        expect(source).not_to match(/Rack::Attack|safelist/),
          "#{controller}: зʼявилось посилання на edge-шар — межу SEC.32 знято без присуду"
      end
    end
  end

  # -----------------------------------------------------------------------
  # GLOBAL THROTTLE (300 req / 5 min per IP)
  # -----------------------------------------------------------------------
  describe "global throttle (req/ip)" do
    it "allows up to 300 requests per IP within 5 minutes" do
      300.times do
        get "/login", headers: { "REMOTE_ADDR" => "1.2.3.4" }
      end

      # 300th request should still succeed (not 429)
      expect(response.status).not_to eq(429)
    end

    # JSON просить лише останній: сторінка входу в JSON не вміє, а кожну 406 тестове середовище малює сторінкою
    # налагодження — триста таких коштували 20 секунд.
    it "throttles the 301st request from the same IP" do
      300.times { get "/login", headers: { "REMOTE_ADDR" => "1.2.3.5" } }
      expect(response).to have_http_status(:ok)

      get "/login", headers: { "REMOTE_ADDR" => "1.2.3.5", "Accept" => "application/json" }
      expect(response).to have_http_status(:too_many_requests)
      body = JSON.parse(response.body)
      expect(body["error"]).to eq("Rate limit exceeded")
      expect(response.headers["Retry-After"]).to be_present
    end

    # 🔴 Кожна нова тривога змушує кожну відкриту вкладку перечитати сторінку, тож у пожежу ліміт адреси вичерпав би
    # сам сервер, і контора за одним NAT лишилась би без дашборда.
    describe "for people who have signed in" do
      let(:office) { "203.0.113.20" }

      it "counts them apart from the address they share" do
        sign_in_from(office)
        301.times { get "/login", headers: { "REMOTE_ADDR" => office } }
        expect(response).to have_http_status(:ok)

        reset!
        301.times { get "/login", headers: { "REMOTE_ADDR" => office } }
        expect(response).to have_http_status(:too_many_requests)
      end

      it "still has a ceiling for one session" do
        sign_in_from(office)
        rule = Rack::Attack.throttles["req/session"]
        key = Rack::Attack::Request.new("rack.session" => session, "rack.input" => StringIO.new).signed_in_key
        rule.limit.times { Rack::Attack.cache.count("req/session:#{key}", rule.period) }

        get "/login", headers: { "REMOTE_ADDR" => office }

        expect(response).to have_http_status(:too_many_requests)
      end

      # Копія cookie живе в того, хто її вкрав, і після зміни пароля: спільний із власником лічильник давав би їй
      # тримати його кабінет закритим.
      it "does not let a revoked cookie spend the owner's limit" do
        sign_in_from(office)
        stolen = session_cookie
        patch "/account_security/password", headers: { "REMOTE_ADDR" => office },
          params: { current_password: "password12345", new_password: "new-password12345", new_password_confirmation: "new-password12345" }
        expect(response).to have_http_status(:redirect)
        own = session_cookie # банка cookie тут одна: відповідь злодієві затерла б у ній cookie власника

        11.times { patch "/account_security/password", headers: { "REMOTE_ADDR" => "198.51.100.1", "HTTP_COOKIE" => stolen } }
        expect(response).to have_http_status(:too_many_requests)
        patch "/account_security/password", params: { current_password: "wrong" }, headers: { "REMOTE_ADDR" => office, "HTTP_COOKIE" => own }

        expect(response).to have_http_status(:unprocessable_content)
      end

      # Копія чинної cookie ділить лічильник із власником, доки він не ввійде наново: тоді його кабінет знову його.
      it "gives the owner a fresh limit with a fresh sign-in" do
        user = sign_in_from(office)
        11.times { patch "/account_security/password", headers: { "REMOTE_ADDR" => office } }
        expect(response).to have_http_status(:too_many_requests)

        reset!
        sign_in_from(office, user)
        patch "/account_security/password", headers: { "REMOTE_ADDR" => office }
        expect(response).to have_http_status(:unprocessable_content)
      end
    end

    # Кожен /ready ходить у базу й двічі в Redis, тож без ліміту це найдорожчі двері, відчинені чужим. Проба
    # kamal-proxy приходить із приватної адреси, і її звільняє safelist, а не виняток за шляхом.
    it "throttles strangers on /ready, but never the proxy's own probe" do
      allow(SilkenNet::HealthProbes).to receive_messages(database_reachable?: true, redis_reachable?: true)

      301.times { get "/ready", headers: { "REMOTE_ADDR" => "172.18.0.5" } }
      expect(response).to have_http_status(:ok)

      301.times { get "/ready", headers: { "REMOTE_ADDR" => "1.2.3.7" } }
      expect(response).to have_http_status(:too_many_requests)
    end

    it "does not throttle requests to /assets or /up" do
      301.times do
        get "/up", headers: { "REMOTE_ADDR" => "1.2.3.6" }
      end

      expect(response.status).not_to eq(429)
    end
  end

  # -----------------------------------------------------------------------
  # TELEMETRY THROTTLE (60 req / 1 min)
  # -----------------------------------------------------------------------
  describe "telemetry throttle (telemetry/uid)" do
    let(:limit) { Rack::Attack.throttles["telemetry/uid"].limit }

    # Розганяємо IP і тримаємо UID сталим: з IP-ключем приклад був би недосяжний, тож він пінить сам дискримінатор.
    it "throttles a gateway UID at its own limit even across rotating IPs" do
      (limit + 1).times do |i|
        get "/telemetry/live", headers: {
          "REMOTE_ADDR" => "5.6.#{i / 250}.#{i % 250 + 1}",
          "HTTP_X_GATEWAY_UID" => "UID-SUSTAINED",
          "Accept" => "application/json"
        }
      end

      expect(response).to have_http_status(:too_many_requests)
      expect(response.media_type).to eq("application/json")
      expect(JSON.parse(response.body)).to eq("error" => "Rate limit exceeded")
    end

    it "throttles one address that names no UID" do
      (limit + 1).times { get "/telemetry/live", headers: { "REMOTE_ADDR" => "5.6.7.8" } }

      expect(response).to have_http_status(:too_many_requests)
    end

    it "counts a signed-in reader by session, not by the office address" do
      sign_in_from("5.6.7.9")
      (limit + 1).times { get "/telemetry/live", headers: { "REMOTE_ADDR" => "5.6.7.9" } }
      expect(response).to have_http_status(:too_many_requests)

      reset!
      sign_in_from("5.6.7.9")
      get "/telemetry/live", headers: { "REMOTE_ADDR" => "5.6.7.9" }
      expect(response).to have_http_status(:ok)
    end

    it "buckets by X-Gateway-UID when present and falls back to the IP" do
      discriminator = Rack::Attack.throttles["telemetry/uid"].block

      with_uid = Rack::Attack::Request.new(
        "PATH_INFO" => "/telemetry/live", "REMOTE_ADDR" => "5.6.7.9",
        "HTTP_X_GATEWAY_UID" => "SNET-Q-AABB0011", "rack.input" => StringIO.new
      )
      without_uid = Rack::Attack::Request.new(
        "PATH_INFO" => "/telemetry/live", "REMOTE_ADDR" => "5.6.7.9", "rack.input" => StringIO.new
      )
      off_path = Rack::Attack::Request.new(
        "PATH_INFO" => "/up", "REMOTE_ADDR" => "5.6.7.9",
        "HTTP_X_GATEWAY_UID" => "SNET-Q-AABB0011", "rack.input" => StringIO.new
      )

      expect(discriminator.call(with_uid)).to eq("SNET-Q-AABB0011")
      expect(discriminator.call(without_uid)).to eq("5.6.7.9")
      expect(discriminator.call(off_path)).to be_nil
    end
  end

  # -----------------------------------------------------------------------
  # LOGIN THROTTLE (10 req / 1 min)
  # -----------------------------------------------------------------------
  describe "login throttle (logins/ip)" do
    # [SEC.32] Обмежувачів тут два, і лічать вони різне: контролерний — обліковий запис, крайовий — мережу. Тож
    # один запис спиняє контролер, а багатьох людей з однієї мережі — край. Кожна межа має свій приклад.
    it "тримає контролерний ліміт /login НИЖЧЕ за поріг logins/ip" do
      6.times do
        post "/login",
          params: { email: "a@b.com", password: "wrong" },
          headers: { "REMOTE_ADDR" => "9.8.7.9" }
      end

      # 6 < 11, тож Rack::Attack тут спрацювати не може за побудовою: 429 на
      # шостому запиті доводить, що відповів КОНТРОЛЕР. Форму цієї відповіді
      # (HTML-сторінка, не JSON-блоб) пінить `sessions_controller_spec` [SEC.25].
      expect(response).to have_http_status(:too_many_requests)
    end

    it "stops the eleventh sign-in a minute from one network, whoever it is for" do
      11.times do |i|
        post "/login",
          params: { email: "person-#{i}@example.com", password: "wrong" },
          headers: { "REMOTE_ADDR" => "9.8.7.11", "Accept" => "application/json" }
      end

      expect(response).to have_http_status(:too_many_requests)
      expect(JSON.parse(response.body)).to eq("error" => "Rate limit exceeded")
    end

    # 🔴 [SEC.29] Фінальний крок ланцюга зареєстровано як **PATCH** (`routes.rb`), а
    # правило доти читало лише `request.post?` — тобто єдиний крок, що реально
    # МІНЯЄ пароль, не лімітувався взагалі. Пін саме на дієслові: сусідній
    # `account_security`-throttle цю вісь уже знав, тож розходження сиділо в межах
    # одного файла.
    #
    # ⚠️ Цей приклад — не дублікат гейта `spec/security/path_literal_route_consistency`:
    # той доводить, що ШЛЯХ живий, а цей — що ПРАВИЛО на нього реагує. Перший
    # лишався зеленим на цьому дефекті, бо Rack::Attack працює до роутера.
    it "throttles password-reset PATCHes, not just POSTs" do
      11.times do
        patch "/reset_password",
          params: { token: "irrelevant", user: { password: "x" } },
          headers: { "REMOTE_ADDR" => "9.8.7.5" }
      end

      expect(response).to have_http_status(:too_many_requests)
    end
  end

  # -----------------------------------------------------------------------
  # ACCOUNT SECURITY THROTTLE (10 req / 1 min) [SEC.16]
  # -----------------------------------------------------------------------
  # 🔴 [TEST.11] Правило стерегло step-up brute-force (підбір `current_password`
  # на зміні пароля й відв'язуванні ідентичностей) БЕЗ жодного поведінкового
  # приклада — при тому, що сусідній `logins/ip` свій має. Досяжність тут не
  # припущена, а перевірена за критерієм `04_06 §B.2` #17: ліміт (10) МЕНШИЙ за
  # поріг Fail2Ban (15), а обидва механізми ключаться на ту саму IP, тож 429
  # приходить на 11-му запиті — раніше, ніж бан на 15-му. (Саме цією перевіркою
  # `m2m_auth/ip` виявився недосяжним: там ліміт 15 не менший за 15.)
  describe "account security throttle (account_security/session)" do
    # Краденою cookie пароль підбирали б із нової адреси щоразу.
    it "stops guessing the current password with one session from many addresses" do
      user = create(:user, password: "password12345", organization: create(:organization))
      post "/login", params: { email: user.email_address, password: "password12345" }, headers: { "REMOTE_ADDR" => "198.51.100.1" }

      11.times do |i|
        patch "/account_security/password",
          params: { user: { current_password: "wrong", password: "x" } },
          headers: { "REMOTE_ADDR" => "198.51.100.#{i + 2}" }
      end

      expect(response).to have_http_status(:too_many_requests)
    end

    it "throttles password-change PATCHes after 10 per minute" do
      11.times do
        patch "/account_security/password",
          params: { user: { current_password: "wrong", password: "x" } },
          headers: { "REMOTE_ADDR" => "9.8.7.3" }
      end

      expect(response).to have_http_status(:too_many_requests)
    end

    # Друге дієслово — і воно не церемоніальне: єдина DELETE-дія цього периметра
    # НЕЗВОРОТНА (стирання акаунта), тобто саме та, де перебір `current_password`
    # коштує найдорожче. Решту записуючих маршрутів префікса бере з роутера
    # `spec/security/path_literal_route_consistency_spec.rb`.
    it "throttles account-erasure DELETEs on the same rule" do
      11.times do
        delete "/account_security/erase",
          headers: { "REMOTE_ADDR" => "9.8.7.2" }
      end

      expect(response).to have_http_status(:too_many_requests)
    end
  end

  # -----------------------------------------------------------------------
  # M2M AUTH THROTTLE (15 req / 1 min)
  # -----------------------------------------------------------------------
  describe "m2m auth throttle (m2m_auth/ip)" do
    it "registers the m2m_auth throttle rule" do
      throttle = Rack::Attack.throttles["m2m_auth/ip"]
      expect(throttle).to be_present
    end

    # 🔴 [TEST.10] Назва доти обіцяла throttle, а хедж приймав і 403 — тобто приклад
    # не розрізняв двох механізмів і був би зелений зі знятим правилом. Тут ліміт
    # (15) НЕ менший за поріг Fail2Ban (15), а дискримінатор у обох — та сама IP,
    # тож на невдалій автентифікації названий throttle недосяжний У ПРИНЦИПІ:
    # блок-лист у Rack::Attack виконується перед throttle'ами. Приклад тепер
    # тверджує рівно те, що відбувається; сам throttle лишається осмисленим для
    # УСПІШНОЇ автентифікації (200 не годує Fail2Ban) — саме від Ed25519-DoS.
    it "bans a flood of failed m2m auth by Fail2Ban, not by the m2m throttle" do
      16.times do
        post "/api/v1/auth/m2m_token",
          params: { did: "SNET-Q-TEST0001", timestamp: Time.current.iso8601, signature: "a" * 128 },
          headers: { "REMOTE_ADDR" => "203.0.113.40" },
          as: :json
      end

      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)).to eq("error" => "Forbidden")
    end
  end

  # -----------------------------------------------------------------------
  # FAIL2BAN
  # -----------------------------------------------------------------------
  describe "fail2ban (401/404 scanner detection)" do
    def visit(path, ip, **headers)
      get path, headers: { "REMOTE_ADDR" => ip }.merge(headers)
    end

    # 🔴 Захищена сторінка віддає людині без сесії форму входу зі статусом 401. Це не спроба: за одним NAT
    # сайт за ранок відкривають і пʼятнадцятеро, а лист про пожежу веде на такі сторінки прямо.
    it "never bans an office for opening the site without a session" do
      (FAIL2BAN_MAXRETRY + 1).times { visit("/", "6.6.6.1", "Accept" => "text/html") }
      expect(response).to have_http_status(:unauthorized)

      visit("/login", "6.6.6.1")
      expect(response).to have_http_status(:ok)
    end

    it "bans an address that keeps guessing tokens" do
      (FAIL2BAN_MAXRETRY + 1).times do
        visit("/users/me", "6.6.6.6", "Authorization" => "Bearer здогад", "Accept" => "application/json")
      end

      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)).to eq("error" => "Forbidden")
    end

    # Одна /64 — один клієнт: адресу в ній міняють щозапиту.
    it "bans the whole IPv6 /64 a scanner rotates through" do
      (FAIL2BAN_MAXRETRY + 1).times { |i| visit("/wp-login.php", "2001:db8:6:6::#{(i + 1).to_s(16)}") }

      expect(response).to have_http_status(:forbidden)
    end

    it "bans an address that probes for paths that do not exist" do
      (FAIL2BAN_MAXRETRY + 1).times { visit("/wp-login.php", "6.6.6.7") }

      expect(response).to have_http_status(:forbidden)
    end

    # 🔴 Чужі мертві шляхи за тим самим NAT забирали б у диспетчера дашборд посеред пожежі. Хто ввійшов, той
    # відповідає за себе, і лише за себе.
    describe "around people who have signed in" do
      let(:office) { "6.6.6.8" }

      it "leaves a signed-in colleague alone when the network is banned" do
        sign_in_from(office)
        own = session_cookie
        reset!

        (FAIL2BAN_MAXRETRY + 1).times { visit("/wp-login.php", office) }
        expect(response).to have_http_status(:forbidden)

        visit("/dashboard", office, "HTTP_COOKIE" => own)
        expect(response).to have_http_status(:ok)
      end

      it "bans a signed-in scanner without shutting the office out" do
        sign_in_from(office)
        (FAIL2BAN_MAXRETRY + 1).times { visit("/wp-login.php", office) }
        expect(response).to have_http_status(:forbidden)

        reset!
        visit("/login", office)
        expect(response).to have_http_status(:ok)
      end
    end
  end

  # -----------------------------------------------------------------------
  # THROTTLED RESPONSE FORMAT
  # -----------------------------------------------------------------------
  describe "throttled response" do
    # Вікно — хвилина, тож на її 13-й секунді лишається 47: ціле вікно, віддане замість решти, тут видно.
    before { travel_to Time.zone.local(2027, 1, 1, 12, 0, 13) }

    def refused_login(ip, **headers)
      11.times { |i| post "/login", params: { email: "person-#{i}@example.com", password: "wrong" }, headers: { "REMOTE_ADDR" => ip }.merge(headers) }
    end

    def ban(ip)
      (FAIL2BAN_MAXRETRY + 1).times { get "/wp-login.php", headers: { "REMOTE_ADDR" => ip, "Accept" => "text/html" } }
    end

    def page = Nokogiri::HTML5(response.body)

    def page_refresh = page.at_css('meta[http-equiv="refresh"]')["content"]

    it "returns JSON with error message and the seconds left in the window" do
      refused_login("2.3.4.5", "Accept" => "application/json")

      expect(response).to have_http_status(:too_many_requests)
      expect(response.media_type).to eq("application/json")
      expect(JSON.parse(response.body)).to eq("error" => "Rate limit exceeded")
      expect(response.headers["Retry-After"]).to eq("47")
    end

    # 🔴 На не-HTML відповідь Turbo перезавантажує вкладку цілком: замість списку тривог — голий JSON без скрипта й
    # сокета, і нові пожежі на тому екрані не зʼявляться, доки хтось не оновить його руками.
    it "gives a browser a page that comes back by itself once the window is over" do
      refused_login("2.3.4.6", "Accept" => "text/html, application/xhtml+xml")

      expect(response).to have_http_status(:too_many_requests)
      expect(response.media_type).to eq("text/html")
      expect([ page_refresh, response.headers["Retry-After"] ]).to eq(%w[47 47])
    end

    # Вкладка натрапляє на бан будь-якої миті, а не на його початку: повний строк від миті запиту тримав би її мертвою
    # і після кінця.
    it "brings a banned tab back within a minute of the end, wherever in the ban it started" do
      ban("2.3.4.7")
      travel 29.minutes
      get "/login", headers: { "REMOTE_ADDR" => "2.3.4.7", "Accept" => "text/html" }

      expect(response).to have_http_status(:forbidden)
      expect(response.media_type).to eq("text/html")
      expect(page_refresh.to_i).to be_between(1, 60)

      travel page_refresh.to_i.seconds
      get "/login", headers: { "REMOTE_ADDR" => "2.3.4.7", "Accept" => "text/html" }
      expect(response).to have_http_status(:ok)
    end

    # Чий це екран, край не знає: запис людини ще не прочитано.
    it "explains itself in every language of the app" do
      refusals = [ -> { refused_login("2.3.4.8", "Accept" => "text/html") }, -> { ban("2.3.4.9") } ]
      refusals.each do |refuse|
        refuse.call
        texts = page.css("p").to_h { |paragraph| [ paragraph["lang"], paragraph.text ] }

        expect(texts.keys).to match_array(I18n.available_locales.map(&:to_s))
        expect(texts.values.uniq.size).to eq(I18n.available_locales.size)
      end
      expect(page.css("p").map(&:text)).to all(include((FAIL2BAN_BANTIME / 60).to_s)) # строк бану — зі сталої, не з перекладу
    end

    # Без власної іконки браузер іде по /favicon.ico, а це 404 — лічильник бану тієї самої контори.
    it "brings its own icon" do
      refused_login("2.3.4.10", "Accept" => "text/html")

      expect(Rails.public_path.join(page.at_css('link[rel="icon"]')["href"].delete_prefix("/"))).to exist
    end
  end

  # -----------------------------------------------------------------------
  # MIDDLEWARE PRESENCE
  # -----------------------------------------------------------------------
  describe "middleware stack" do
    it "includes Rack::Attack in the middleware stack" do
      middlewares = Rails.application.middleware.map(&:name)
      expect(middlewares).to include("Rack::Attack")
    end

    it "includes RackAttackFailCounter::Middleware after Rack::Attack" do
      middlewares = Rails.application.middleware.map(&:name)
      rack_attack_idx = middlewares.index("Rack::Attack")
      fail_counter_idx = middlewares.index("RackAttackFailCounter::Middleware")

      expect(rack_attack_idx).to be_present
      expect(fail_counter_idx).to be_present
      expect(fail_counter_idx).to be > rack_attack_idx
    end
  end

  # -----------------------------------------------------------------------
  # CONFIGURATION
  # -----------------------------------------------------------------------
  describe "configuration" do
    # 🔴 [TEST.10] Правила нижче не мають поведінкового приклада на власний ліміт,
    # і причина записана прозою: на неавтентифікованому трафіку їх заступає
    # Fail2Ban, бо дискримінатор у них той самий (IP), а поріг бану нижчий. Проза
    # про МЕХАНІЗМ мусить бути фальсифіковною — інакше хтось опустить ліміт нижче
    # порогу, пояснення стане хибним, і нічого не почервоніє. Цей приклад і є та
    # фальсифіковність: щойно ліміт опускається під поріг, названий throttle стає
    # досяжним, і йому потрібен СВІЙ поведінковий приклад, а не пояснення.
    #
    # ⚠️ Критерій членства (щоб наступний throttle класифікували, а не вгадали):
    # дискримінатор = IP **І** ліміт ≥ порогу бану **І** шлях на невдалій спробі
    # віддає 401/404, тобто сам годує Fail2Ban. `logins/ip` і `account_security/session`
    # сюди не входять (ліміт 10 < 15 — досяжні), `telemetry/uid` теж ні: читання
    # без токена бану не годує, і саме тому він має власний поведінковий приклад.
    #
    # 🔴 [SEC.32] Але сам цей критерій знає лише ОДНОГО заступника, а їх ДВА:
    # другий — Rails-нативний `rate_limit` У КОНТРОЛЕРІ, і він не має жодної з
    # трьох ознак вище (порогу бану немає, статус на невдалій спробі байдужий),
    # тобто критерій відсіював би його завжди. Заступає він за іншим правилом:
    # менший ліміт на тому самому шляху відповідає РАНІШЕ. Класифікуючи наступний
    # throttle, питай не лише «чи годує він Fail2Ban», а «який ЩЕ механізм на цьому
    # шляху відповість раніше і чи лічить він те саме» — перелік бери прогоном
    # `grep -rn rate_limit app/controllers/`.
    # 🔴 `helium_sos/ip` доданий 2026-08-03 після adversarial-проходу: він підпадає
    # під усі три умови (30 ≥ 15, IP-keyed, невдалий HMAC → 401), а список без
    # нього суперечив власній назві «every» — рівно той розрив назви й твердження,
    # який цей пункт і полює.
    let(:shadowed_by_fail2ban) { %w[m2m_auth/ip helium_sos/ip] }

    # Кожне правило, що лічить адресу, мусить лічити мережу: з повною адресою IPv6 воно не спрацює ніколи.
    it "never keys a rule by a full IPv6 address" do
      env = { "REMOTE_ADDR" => "2001:db8:1:2:aaaa::1", "rack.input" => StringIO.new, "REQUEST_METHOD" => "POST" }
      paths = %w[/login /telemetry/live /account_security/password /api/v1/auth/m2m_token /api/v1/telemetry/helium]
      keys = paths.flat_map do |path|
        Rack::Attack.throttles.values.filter_map { |rule| rule.block.call(Rack::Attack::Request.new(env.merge("PATH_INFO" => path))) }
      end

      expect(keys.uniq).to eq([ "2001:db8:1:2::" ])
    end

    it "registers all expected throttle rules" do
      # Order doesn't matter — `contain_exactly` is set-equality.
      expect(Rack::Attack.throttles.keys).to contain_exactly(
        "req/ip", "req/session", "telemetry/uid", "logins/ip", "m2m_auth/ip",
        "helium_sos/ip", "account_security/session"
      )
    end

    it "uses MemoryStore for cache in test environment" do
      expect(Rack::Attack.cache.store).to be_a(ActiveSupport::Cache::MemoryStore)
    end


    it "keeps every Fail2Ban-shadowed throttle at or above the ban threshold" do
      shadowed_by_fail2ban.each do |name|
        limit = Rack::Attack.throttles.fetch(name).limit
        expect(limit).to be >= FAIL2BAN_MAXRETRY,
          "#{name}: ліміт #{limit} тепер нижчий за поріг Fail2Ban #{FAIL2BAN_MAXRETRY}, " \
          "отже правило СТАЛО досяжним — напиши йому поведінковий приклад на 429 " \
          "замість пояснення, чому його немає (`04_06 §B.2` #17)"
      end
    end
  end
end
