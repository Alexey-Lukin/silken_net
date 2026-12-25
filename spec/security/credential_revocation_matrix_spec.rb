# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# Людина міняє пароль, бо телефон украли, — і жоден ключ, виданий доти, не сміє лишитись. Рядок таблиці — подія й УСЕ, що
# після неї ще працює; решта мусить бути мертва (`04_03 §1.2`). Кожен ключ пробують запитом, а не читають у коді, — крім
# вкладки: її сокет живе, доки не прийшла команда його розірвати. Новий спосіб увійти, про який подія забула, червоніє тут —
# варто додати його в `working`.
RSpec.describe "Матриця: що перестає працювати після чого", type: :request do
  include RouteMatrix

  browsers = [ "цей браузер", "копія його cookie", "інший пристрій", "його відкрита вкладка" ]
  tokens = [ "Bearer", "токен Королеви", "посилання скидання" ]
  factors = [ "запасний код", "недороблений вхід" ]

  # Подія дістає cookie цього браузера й повертає ту, що в нього після неї. Без запиту — консоль.
  events = {
    "вихід" => [ ->(here) { browse(here) { delete "/logout" } }, [ *browsers.last(2), *tokens, *factors ] ],
    # Bearer рядком входу не гасять (`04_03 §1.2`), а пароль лишається чинним.
    "кінець усіх входів" => [ ->(here) { person.sessions.destroy_all && here }, [ *tokens, *factors ] ],
    "зміна пароля" => [ ->(here) { browse(here) { patch "/account_security/password", params: step_up(new_password: new_password, new_password_confirmation: new_password) } },
                        [ "цей браузер", "запасний код" ] ],
    "скидання пароля" => [ ->(here) { reset_password(person.generate_token_for(:password_reset), new_password) && here }, [ "запасний код" ] ],
    # Усе, видане доти, другого фактора не бачило.
    "увімкнення 2FA" => [ ->(here) { enable_mfa(here) }, [ "цей браузер" ] ],
    "вимкнення 2FA" => [ ->(here) { browse(here) { patch "/account_security/mfa", params: step_up } }, [ *browsers, *tokens, "недороблений вхід" ] ],
    "нові запасні коди" => [ ->(here) { browse(here) { post "/account_security/mfa_recovery_codes", params: step_up } },
                             [ *browsers, *tokens, "недороблений вхід" ] ],
    # Ключ лишається, а права читають із рядка людини щоразу (приклад нижче). Вкладка теж: стріми з даними рівні для всіх
    # ролей організації, а рольовий несе лише привід перечитати (`06_04 §5.9`).
    "пониження ролі" => [ ->(here) { person.update!(role: :subscriber) && here }, [ *browsers, *tokens, *factors ] ],
    # Обидві події забирають організацію, чию сторінку людина тримає відкритою. Розірвати сокет тут замало: вкладка, що
    # спала, підключилась би знову сама — чинним cookie й на ті самі імена, — тож гасне сам вхід.
    "втрата super_admin" => [ ->(here) { person.update!(role: :admin) && here }, [ *tokens, *factors ] ],
    # Королева лишається в старій організації, а її токен стоїть на людині, яка пішла.
    "перенесення в іншу організацію" => [ ->(here) { person.update!(organization: elsewhere) && here },
                                          [ *tokens, *factors ] - [ "токен Королеви" ] ],
    "стирання акаунта" => [ ->(here) { browse(here) { delete "/account_security/erase", params: step_up } }, [] ]
  }

  let(:person) { create(:user, :admin, organization: create(:organization, name: "Old home"), otp_secret: ROTP::Base32.random, otp_required_for_login: true) }
  let(:elsewhere) { create(:organization, name: "New home") }
  let(:new_password) { "another-long-one" }
  let!(:codes) { person.generate_recovery_codes! }

  before { prepare_matrix }

  events.each do |event, (act, alive)|
    it "#{event}: працює далі — #{alive.presence&.join(", ") || "нічого"}" do
      person.update!(otp_required_for_login: false) if event == "увімкнення 2FA"
      person.update!(role: :super_admin) if event == "втрата super_admin"
      phone = ROTP::TOTP.new(person.otp_secret) # застосунок в украденому телефоні
      here, there = sign_in, sign_in
      tab = "action_cable/#{person.sessions.last.to_gid_param}"
      bearer, queen, link = %i[api_access m2m_access password_reset].map { |purpose| person.generate_token_for(purpose) }
      halfway = browse({}) { post "/login", params: credentials }

      ActionCable.server.pubsub.clear
      browser = instance_exec(here, &act)

      working = {
        "його відкрита вкладка" => ActionCable.server.pubsub.broadcasts(tab).empty?,
        "цей браузер" => signed_in?(browser),
        "копія його cookie" => signed_in?(here),
        "інший пристрій" => signed_in?(there),
        "Bearer" => signed_in?({ headers: { "Authorization" => "Bearer #{bearer}" } }),
        "токен Королеви" => aside { post("/api/v1/auth/m2m_token/refresh", headers: { "Authorization" => "Bearer #{queen}" }) == 201 },
        "посилання скидання" => aside { reset_password(link, "a-third-long-one") && led_to?("/login") },
        "запасний код" => [ RouteMatrix::PASSWORD, new_password ].any? { |password| second_factor?(password, codes.last) },
        "недороблений вхід" => aside(as: halfway) { post("/login/mfa", params: { otp_code: phone.now }) && led_to?("/dashboard") }
      }
      expect(working.select { |_, works| works }.keys).to match_array(alive)
    end
  end

  # Пароль змінили, поки чужий запит був у польоті: рядок людини він уже прочитав, а записати ще не встиг. Перекрити новий
  # пароль чи дістати вхід уже з новою сіллю він не сміє.
  in_flight = {
    "увімкнення 2FA" => [ -> { password_changes_at(:touch_visit!) },
                          ->(here) { browse(here) { patch "/account_security/mfa_setup", params: step_up(otp_code: totp) } } ],
    "зміна пароля" => [ -> { password_changes_at(:touch_visit!) },
                        ->(here) { browse(here) { patch "/account_security/password", params: step_up(new_password: "a-third-long-one", new_password_confirmation: "a-third-long-one") } } ],
    "скидання за посиланням" => [ -> { password_changes_after_link },
                                  ->(_here) { browse({}) { reset_password(person.generate_token_for(:password_reset), "a-third-long-one") } } ],
    "другий фактор" => [ -> { password_changes_at(:verify_totp!) },
                         ->(_here) { browse(browse({}) { post "/login", params: credentials }) { post "/login/mfa", params: { otp_code: totp } } } ]
  }

  in_flight.each do |request, (change, act)|
    it "#{request}, посеред якого пароль змінили, новому не заважає" do
      person.update!(otp_required_for_login: false) if request == "увімкнення 2FA"
      here = sign_in
      instance_exec(&change)

      browser = instance_exec(here, &act)

      expect(person.reload.authenticate(new_password)).to be_truthy
      expect(signed_in?(browser)).to be(false)
    end
  end

  # Живий ключ не несе прав: ні роль, ні організація в ньому не записані. Перенесення переживає лише Bearer.
  it "після пониження старі cookie й Bearer мають уже нові права, а після перенесення — Bearer" do
    bearer = { headers: { "Authorization" => "Bearer #{person.generate_token_for(:api_access)}" } }
    look = ->(path, key) { aside(as: key) { get path, headers: { **key.fetch(:headers, {}), "Accept" => "application/json" }; [ response.status, response.parsed_body["organization"] ] } }
    keys = [ sign_in, bearer ]
    expect(keys.map { |key| look.("/audit_logs", key).first }).to all(eq(200))
    expect(look.("/reports", bearer)).to eq([ 200, "Old home" ])

    person.update!(role: :subscriber)
    expect(keys.map { |key| look.("/audit_logs", key).first }).to all(eq(403))

    person.update!(organization: elsewhere)
    expect(look.("/reports", bearer)).to eq([ 200, "New home" ])
  end

  # --- ДІЇ ---

  # Запити з cookie, які лишають слід; повертає cookie після них.
  def browse(as)
    reset!
    cookies[session_cookie] = as[:cookie] if as[:cookie]
    yield
    { cookie: cookies[session_cookie] }
  end

  # Другий фактор — щоразу інший запасний код: той самий шестизначний удруге не приймуть.
  def sign_in
    browse({}) do
      post "/login", params: credentials
      post "/login/mfa", params: { recovery_code: codes.shift } if person.mfa_enabled?
      expect(response).to redirect_to("/dashboard")
    end
  end

  def enable_mfa(here)
    browse(browse(here) { post "/account_security/mfa_setup" }) do
      patch "/account_security/mfa_setup", params: step_up(otp_code: ROTP::TOTP.new(person.reload.otp_secret).now)
      expect(person.reload).to be_mfa_enabled
    end
  end

  def credentials = { email: person.email_address, password: RouteMatrix::PASSWORD }

  def totp = ROTP::TOTP.new(person.otp_secret).now

  def step_up(**params) = { current_password: RouteMatrix::PASSWORD, **params }

  def reset_password(token, password) = patch("/reset_password", params: { token:, password:, password_confirmation: password })

  # Інший запит міняє пароль один раз — щойно цей, уже з рядком людини в руках, кличе `method`.
  def password_changes_at(method)
    changed = false
    allow_any_instance_of(User).to receive(method).and_wrap_original do |original, *args|
      User.find(person.id).update!(password: new_password) unless changed
      changed = true
      original.call(*args)
    end
  end

  def password_changes_after_link
    allow(User).to receive(:find_by_token_for).and_wrap_original do |find, *args|
      found = find.call(*args)
      User.find(person.id).update!(password: new_password) if found
      found
    end
  end

  # --- ПРОБИ ---

  def signed_in?(key) = aside(as: key) { get("/users/me", headers: key.fetch(:headers, {})) == 200 }

  def second_factor?(password, recovery_code)
    aside do
      post "/login", params: { email: person.email_address, password: }
      led_to?("/login/mfa") && post("/login/mfa", params: { recovery_code: }) && led_to?("/dashboard")
    end
  end

  def led_to?(path) = response.redirect? && URI(response.location).path == path
end
