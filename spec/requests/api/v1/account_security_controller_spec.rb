# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V1::AccountSecurityController, type: :request do
  let(:organization) { create(:organization) }
  let(:user) { create(:user, organization: organization, password: "password12345") }
  let(:token) { user.generate_token_for(:api_access) }
  let(:headers) { { "Authorization" => "Bearer #{token}" } }

  # =========================================================================
  # GET /account_security
  # =========================================================================
  describe "GET /account_security" do
    it "returns security status as JSON" do
      get "/account_security", headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      body = response.parsed_body

      expect(body).to include("mfa_enabled", "recovery_codes_remaining", "has_password")
      expect(body["mfa_enabled"]).to be false
      expect(body["has_password"]).to be true
    end

    it "returns 401 without authentication" do
      get "/account_security", as: :json
      expect(response).to have_http_status(:unauthorized)
    end
  end

  # =========================================================================
  # PATCH /account_security/mfa — Toggle MFA
  # =========================================================================
  describe "PATCH /account_security/mfa" do
    # ✅ [S6.21] Enable через toggle НЕ піднімає прапорець і після білда: тепер
    # він шле в setup-флоу (секрет + пароль і verify), бо сліпе увімкнення лишилось би
    # заявкою без доведеного володіння автентифікатором.
    it "sends the enable direction into the setup flow without raising the flag" do
      patch "/account_security/mfa", headers: headers, as: :json

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body["code"]).to eq("mfa_setup_required")

      # Побічного ефекту бути не може: `generate_recovery_codes!` персистить,
      # тож пін на саму лише відповідь пропустив би записані в БД коди.
      expect(user.reload.otp_required_for_login).to be false
      expect(user.recovery_codes).to be_nil
    end

    it "disables MFA when already enabled (with valid current_password)" do
      user.update!(otp_required_for_login: true, recovery_codes: %w[a b c].to_json)

      patch "/account_security/mfa",
            params: { current_password: "password12345" },
            headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      body = response.parsed_body
      expect(body["mfa_enabled"]).to be false
      expect(user.reload.otp_required_for_login).to be false
      expect(user.recovery_codes).to be_nil
    end

    # =========================================================================
    # STEP-UP AUTH: disabling MFA is a security downgrade, so require a fresh
    # password proof. Tests below pin both the "deny" and "allow" branches.
    # =========================================================================
    it "rejects MFA disable when current_password is wrong" do
      user.update!(otp_required_for_login: true, recovery_codes: %w[a b c].to_json)

      patch "/account_security/mfa",
            params: { current_password: "wrong-password" },
            headers: headers, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(user.reload.otp_required_for_login).to be true
    end

    it "rejects MFA disable when current_password is missing" do
      user.update!(otp_required_for_login: true, recovery_codes: %w[a b c].to_json)

      patch "/account_security/mfa", headers: headers, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(user.reload.otp_required_for_login).to be true
    end

    # Стан `password_digest: nil` НЕ є «OAuth-only» (ARCH.69 ⚫): його пише
    # рівно `Gdpr::AnonymizeUserService`. Гілка лишається fail-OPEN свідомо —
    # дзеркало fail-CLOSED в `erase_account`, дискримінатор = оборотність дії.
    it "allows MFA disable without password challenge when the account has no password_digest" do
      user.update!(otp_required_for_login: true, recovery_codes: %w[a b c].to_json)
      user.update_columns(password_digest: nil)

      patch "/account_security/mfa", headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      expect(user.reload.otp_required_for_login).to be false
    end
  end

  # =========================================================================
  # PATCH /account_security/password — Change Password
  # =========================================================================
  describe "PATCH /account_security/password" do
    it "changes password with correct current password" do
      patch "/account_security/password", headers: headers, params: {
        current_password: "password12345",
        new_password: "new_secure_pass_1",
        new_password_confirmation: "new_secure_pass_1"
      }, as: :json

      expect(response).to have_http_status(:ok)
      expect(user.reload.authenticate("new_secure_pass_1")).to be_truthy
    end

    it "rejects wrong current password" do
      patch "/account_security/password", headers: headers, params: {
        current_password: "wrong_password",
        new_password: "new_secure_pass_1",
        new_password_confirmation: "new_secure_pass_1"
      }, as: :json

      expect(response).to have_http_status(:unprocessable_content)

      # 🔴 [TEST.12 вісь D] Без цих двох рядків приклад доводив лише КОД відповіді:
      # 422 із мовчки зміненим паролем пройшов би зеленим під назвою «rejects».
      # Асиметрія й указала на дірку — сусідній позитивний приклад свій наслідок
      # звіряє (`authenticate("new_secure_pass_1")`), а негативний не звіряв нічого.
      # Пін тримає ОБИДВА боки: старий пароль ще діє, новий — ні.
      expect(user.reload.authenticate("password12345")).to be_truthy
      expect(user.reload.authenticate("new_secure_pass_1")).to be_falsey
    end

    it "rejects too short new password" do
      patch "/account_security/password", headers: headers, params: {
        current_password: "password12345",
        new_password: "short",
        new_password_confirmation: "short"
      }, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to include("12")
    end

    # Дзеркало тих самих прикладів у `passwords_controller_spec`.
    [ { x: "new_secure_pass_1" }, [ "new_secure_pass_1" ] ].each do |password|
      it "treats #{password.class.name.downcase} as an empty password, not as a new one" do
        patch "/account_security/password", headers: headers, params: {
          current_password: "password12345", new_password: password, new_password_confirmation: password
        }, as: :json

        expect(response).to have_http_status(:unprocessable_content)
        expect(user.reload.authenticate("password12345")).to be_truthy
      end
    end

    it "rejects mismatched confirmation" do
      patch "/account_security/password", headers: headers, params: {
        current_password: "password12345",
        new_password: "new_secure_pass_1",
        new_password_confirmation: "different_password"
      }, as: :json

      expect(response).to have_http_status(:unprocessable_content)

      # Третя відмова родини не дістала піна на НАСЛІДОК, який два сусіди вище
      # уже мають — та сама асиметрія, лише всередині одного `describe`.
      expect(user.reload.authenticate("password12345")).to be_truthy
      expect(user.reload.authenticate("new_secure_pass_1")).to be_falsey
    end

    # 🔴 [SEC.25] HTML-гілка цих трьох відмов не була пінена ЖОДНИМ прикладом — усі
    # форсують `as: :json`, а статус не змінювався, тож перехід із редиректу на
    # рендер пройшов би повз сюїту непоміченим в обидва боки. Пін тому на ФОРМУ
    # відповіді: людина мусить лишитись У ФОРМІ з поясненням, а не поїхати
    # редиректом на ту саму сторінку зі стертими полями.
    it "лишає людину у формі з поясненням, а не редиректить (браузерна гілка)" do
      patch "/account_security/password",
            headers: headers.merge("Accept" => "text/html"),
            params: {
              current_password: "password12345",
              new_password: "new_secure_pass_1",
              new_password_confirmation: "different_password"
            }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.media_type).to eq("text/html")
      expect(response).not_to be_redirect
      # Помилка озвучується скрінрідером і стоїть у тій самій формі.
      expect(response.body).to include('role="alert"')
      expect(response.body).to include("account_security/password")
    end

    it "allows setting password without current_password when the account has no password_digest" do
      # Єдиний прод-писач цього стану — `Gdpr::AnonymizeUserService`; тут він
      # відтворюється точково (без tombstone-пошти), бо гілка читає лише digest.
      user.update_columns(password_digest: nil)

      patch "/account_security/password", headers: headers, params: {
        new_password: "first_password_1",
        new_password_confirmation: "first_password_1"
      }, as: :json

      expect(response).to have_http_status(:ok)
      expect(user.reload.authenticate("first_password_1")).to be_truthy
    end

    # =========================================================================
    # SESSION REVOCATION: a password change is a security event — other
    # logins on stolen devices must be ended, the initiating one must
    # survive so the user is not bounced out of the dashboard mid-flow.
    # =========================================================================
    context "with session revocation on password change" do
      let(:device) { { "User-Agent" => "FieldTablet/1.0" } }
      let(:new_password) do
        { current_password: "password12345", new_password: "fresh_secure_pass_1", new_password_confirmation: "fresh_secure_pass_1" }
      end

      # Планшети бригади однакові й сидять за однією адресою, тож ні IP, ні User-Agent свого входу не впізнають.
      it "keeps the login that asked, not a twin with the same address and browser" do
        twin = user.sessions.create!(ip_address: "127.0.0.1", user_agent: device["User-Agent"])
        post "/login", params: { email: user.email_address, password: "password12345" }, headers: device
        own = user.sessions.where.not(id: twin.id).sole

        patch "/account_security/password", params: new_password, headers: device

        expect(user.sessions.reload).to eq([ own ])
        get "/account_security", headers: device
        expect(response).to have_http_status(:ok)
      end

      it "ends every login when a Bearer client asks: it has none of its own" do
        user.sessions.create!(ip_address: "10.0.0.99", user_agent: "AnotherDevice/1.0")

        patch "/account_security/password", params: new_password, headers: headers, as: :json

        expect(response).to have_http_status(:ok)
        expect(user.sessions.reload).to be_empty
      end
    end

    # [SEC.16] Cookie-сесія salt-bound: інакше викрадений cookie переживав би password-reset 14 днів.
    context "with a salt-bound dashboard cookie [SEC.16]" do
      it "invalidates a stale cookie after the password changes elsewhere" do
        post "/login", params: { email: user.email_address, password: "password12345" }

        get "/account_security"
        expect(response).to have_http_status(:ok)

        # Зміна пароля «з іншого пристрою» (поза цим cookie-jar)
        user.update!(password: "hijack-survivor-pass-1")

        get "/account_security"
        expect(response).to have_http_status(:unauthorized)
      end

      it "rejects a cookie whose user no longer exists" do
        post "/login", params: { email: user.email_address, password: "password12345" }

        user.sessions.delete_all
        user.reload.destroy!

        get "/account_security"
        expect(response).to have_http_status(:unauthorized)
      end

      it "keeps the initiating session alive across its own password change" do
        post "/login", params: { email: user.email_address, password: "password12345" }

        patch "/account_security/password",
              params: {
                current_password: "password12345",
                new_password: "fresh_secure_pass_3",
                new_password_confirmation: "fresh_secure_pass_3"
              }, as: :json
        expect(response).to have_http_status(:ok)

        get "/account_security"
        expect(response).to have_http_status(:ok)
      end
    end
  end

  # =========================================================================
  # DELETE /account_security/erase — GDPR Art.17 self-service [SEC.18]
  # =========================================================================
  # ⚖️ founder 2026-08-21: запобіжник = step-up на пароль. Механізм
  # (`Gdpr::AnonymizeUserService`) відвантажено раніше з нулем викликачів — ці
  # приклади стережуть саме ДВЕРІ до нього, і кожен пінить НАСЛІДОК, не статус:
  # акт незворотний, тож «повернувся 422» без «дані на місці» нічого не доводить.
  describe "DELETE /account_security/erase" do
    it "anonymizes the account when the password confirms the intent" do
      delete "/account_security/erase",
             params: { current_password: "password12345" }, headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      user.reload
      expect(user.email_address).to end_with("@anonymized.invalid")
      expect(user.password_digest).to be_nil
      expect(user.organization_id).to be_nil
    end

    it "leaves everything intact when the password is wrong" do
      original_email = user.email_address

      delete "/account_security/erase",
             params: { current_password: "wrong-password" }, headers: headers, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      # 🔴 НАСЛІДОК, а не лише код: гілка відмови мусить лишити субʼєкта цілим.
      expect(user.reload.email_address).to eq(original_email)
      expect(user.password_digest).to be_present
    end

    it "refuses an account with no password instead of skipping the step-up" do
      # 🔴 Розходження з `toggle_mfa` НАВМИСНЕ й тут пінується: там акаунт без
      # пароля step-up МИНАЄ (дія оборотна, спільного секрета немає), тут —
      # ВІДМОВА, бо акт незворотний. ⛔ Це НЕ «форма, що чекає першого
      # passwordless/OAuth-входу» — той тригер НЕ НАСТАНЕ (ARCH.69 ⚫): `user.rb`
      # не народжує акаунта без `password_digest`, а єдиний писач цього стану —
      # `Gdpr::AnonymizeUserService`. Отже пін стереже не гіпотетичне майбутнє,
      # а живий шлях: анонімізований акаунт із валідним токеном.
      passwordless = create(:user, organization: organization, password: "password12345")
      passwordless.update_columns(password_digest: nil)
      passwordless_headers = { "Authorization" => "Bearer #{passwordless.generate_token_for(:api_access)}" }

      delete "/account_security/erase",
             params: { current_password: "" }, headers: passwordless_headers, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(passwordless.reload.email_address).not_to end_with("@anonymized.invalid")
    end

    it "records the act in the audit chain BEFORE the mutation" do
      expect {
        delete "/account_security/erase",
               params: { current_password: "password12345" }, headers: headers, as: :json
      }.to change { AuditLog.where(action: "user_anonymized").count }.by(1)

      trail = AuditLog.where(action: "user_anonymized").last
      # Слід не сміє нести жодного старого PII — інакше запис про стирання сам
      # стає його копією (докблок `Gdpr::AnonymizeUserService`).
      expect(trail.metadata.to_s).not_to include("@")
    end

    it "returns 401 without authentication" do
      delete "/account_security/erase", params: { current_password: "password12345" }, as: :json
      expect(response).to have_http_status(:unauthorized)
    end
  end
end
