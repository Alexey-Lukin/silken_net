# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# 🔴 [SEC.30] Гард осі, якої сюїта НЕ БАЧИТЬ ЗА ПОБУДОВОЮ (кожну дію роутера за cookie — `spec/security/csrf_matrix_spec.rb`).
#
# `config/environments/test.rb` вимикає `allow_forgery_protection` — тобто рівно той
# прапорець, що створює дефект. Тому кожна наявна webhook-спека зелена й доводить
# HMAC-логіку, до якої прод НЕ ДОХОДИВ: `protect_from_forgery with: :exception`
# лишав `verify_authenticity_token` у ланцюгу, а `handle_unverified_request`
# пропускає лише Bearer — тож машинний запит із HMAC/Ed25519 у ТІЛІ падав
# `InvalidAuthenticityToken` → `rescue_from StandardError` → 500 ще до свого гарда.
#
# Уражені були ТРИ входи, і третій знайшовся лише свіпом класу; живими лишились два —
# `helium_sos` (аварійний крик Королеви) і `m2m_auth#create` (видача токенів шлюзам —
# без нього M2M не працювала взагалі).
#
# ⚠️ Тому цей файл САМ вмикає прапорець. Пін на «доходить до гарда» (401/404),
# а не на «не 500»: перше падає при знятті `skip_forgery_protection`, друге
# лишилось би зеленим на будь-якій іншій поломці.
RSpec.describe "CSRF на машинному контурі", type: :request do
  around do |example|
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    example.run
  ensure
    ActionController::Base.allow_forgery_protection = original
  end

  describe "POST /api/v1/telemetry/helium" do
    let(:body) { { dev_eui: "AABBCCDDEEFF0011", payload: Base64.strict_encode64("x" * 12) }.to_json }

    around do |example|
      old = ENV["HELIUM_WEBHOOK_SECRET"]
      ENV["HELIUM_WEBHOOK_SECRET"] = "helium-shared-secret"
      example.run
    ensure
      ENV["HELIUM_WEBHOOK_SECRET"] = old
    end

    it "доходить до HMAC-гарда, а не падає на CSRF" do
      post "/api/v1/telemetry/helium",
           params: body,
           headers: { "CONTENT_TYPE" => "application/json", "X-Helium-Signature" => "0" * 64 }

      expect(response).to have_http_status(:unauthorized)
      expect(response.parsed_body["error"]).to eq("Invalid signature")
    end
  end

  describe "POST /api/v1/auth/m2m_token" do
    it "доходить до пошуку пристрою, а не падає на CSRF" do
      post "/api/v1/auth/m2m_token",
           params: { did: "SNET-Q-DEADBEEF", timestamp: Time.current.to_i, signature: "00" }.to_json,
           headers: { "CONTENT_TYPE" => "application/json" }

      # 404 = дійшли до `HardwareKey.find_by` — тобто контролер ВИКОНАВСЯ.
      expect(response).to have_http_status(:not_found)
    end
  end

  # 🔴 Негативний контроль: без нього піни вище доводили б лише «CSRF нікого не
  # турбує», і глобальне зняття захисту лишило б їх зеленими.
  #
  # ⚠️ Доти тут стояла СТРУКТУРНА перевірка — «колбек присутній у ланцюгу» — з
  # поясненням «присутність і є підписом „скоуп звужений"». Це неправда [SEC.31]:
  # `skip_callback` з умовою не видаляє колбек, а підміняє його умовним близнюком
  # із тим самим символом, тож перевірка була однаково зелена для правильного
  # `only: :create` і для ІНВЕРСІЇ `only: :refresh`, яка відкриває саме
  # cookie-досяжну дію. Обсяг зняття тепер пінить `browser_contour_json_spec`
  # порівнянням множин; тут лишається те, чого структурний гейт не вміє — реальний
  # HTTP-запит із увімкненим forgery-protection, тобто ДРУГА, незалежна вісь.
  describe "звуження skip'а — не косметика" do
    it "refresh (cookie-досяжний) НЕ доходить до контролера без CSRF-токена" do
      post "/api/v1/auth/m2m_token/refresh",
           params: {}.to_json,
           headers: { "CONTENT_TYPE" => "application/json" }

      # `handle_unverified_request` пропускає лише Bearer; тут його нема, тож
      # запит гине на CSRF ще до `authenticate_user!`. Саме це й означає, що
      # зняття НЕ накрило `refresh`.
      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  # 🔴 Відмова CSRF — помилка ЗАПИТУ. Доти її ковтав `rescue_from StandardError`, тож клієнт без
  # токена й людина з формою, старшою за сесію, діставали 500 «збій ядра» і рядок CRITICAL у логу.
  describe "браузерний контур: відмова CSRF не вдає збій сервера" do
    let(:password) { "correct-horse-battery" }
    let(:user) { create(:user, organization: create(:organization), password: password, password_confirmation: password) }
    let(:credentials) { { email: user.email_address, password: password } }

    it "JSON-вхід без токена сторінки — 422 із кодом, із токеном — Bearer" do
      post "/login", params: credentials, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["code"]).to eq("csrf_token")

      get "/login"
      token = Nokogiri::HTML5(response.body).at_css("meta[name=csrf-token]")["content"]
      post "/login", params: credentials, headers: { "X-CSRF-Token" => token }, as: :json

      expect(response).to have_http_status(:created)
      expect(response.parsed_body["token"]).to be_present
    end

    it "застаріла форма веде людину назад на сторінку, а не до «збою ядра»" do
      post "/login", params: credentials.merge(authenticity_token: "stale")

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include(I18n.t("errors.api.stale_page"))
    end

    # Обидва запити — в одному потоці, як у Puma: мова першого відвідувача лишається в
    # `I18n.locale`, і відмова CSRF мусить устигнути поставити свою.
    it "каже про застарілу сторінку мовою ЦЬОГО відвідувача, а не попереднього" do
      get "/login", headers: { "Accept-Language" => "lv" }
      expect(response.body).to include('lang="lv"')

      post "/login", params: credentials.merge(authenticity_token: "stale"), headers: { "Accept-Language" => "uk" }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include('lang="uk"', I18n.t("errors.api.stale_page", locale: :uk))
    end
  end
end
