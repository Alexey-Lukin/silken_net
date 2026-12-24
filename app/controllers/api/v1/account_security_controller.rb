# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Api
  module V1
    class AccountSecurityController < BaseController
      # --- СТОРІНКА БЕЗПЕКИ АКАУНТУ ---
      # GET /account_security
      def show
        @user = current_user

        respond_to do |format|
          format.json do
            render json: {
              mfa_enabled: @user.mfa_enabled?,
              recovery_codes_remaining: @user.recovery_codes_remaining,
              has_password: @user.password_digest.present?
            }
          end
          format.html do
            render_dashboard(
              title: t("account_security.title"),
              component: AccountSecurity::Show.new(user: @user)
            )
          end
        end
      end

      # --- DSAR-ЕКСПОРТ [SEC.18] ---
      # GET /account_security/data_export — self-service право доступу (Art.15)
      # у портованій формі (Art.20): файл-attachment, не сторінка. Периметр і
      # межі (що НЕ віддається і чому) — докблок `Gdpr::DataExportService`.
      def data_export
        payload = Gdpr::DataExportService.call(current_user)

        send_data JSON.pretty_generate(payload),
                  filename: "silkennet-data-export-#{Date.current.iso8601}.json",
                  type: "application/json",
                  disposition: "attachment"
      end

      # --- СТИРАННЯ АКАУНТА [SEC.18] ---
      # DELETE /account_security/erase — self-service право на стирання (Art.17).
      # ⚖️ founder 2026-08-21: запобіжник = step-up на пароль, той самий, що вже
      # стоїть на `toggle_mfa` disable нижче. Механізм не новий — `AnonymizeUserService`
      # відвантажено 2026-08-20 із нулем викликачів; це його ДВЕРІ.
      #
      # 🔴 Гард fail-CLOSED, і відмінність від `toggle_mfa` тут НАВМИСНА. Там
      # відсутній пароль step-up МИНАЄ — дія оборотна, тож вимагати доказу нічим.
      # Тут дія НЕЗВОРОТНА (tombstone + знищення сесій), тож відсутність доказу
      # мусить означати ВІДМОВУ, а не пропуск. Дискримінатор — оборотність дії,
      # ніколи «однаковий вигляд коду»: обидві форми різняться одним символом,
      # і симетрія тут виглядала б як охайність.
      def erase_account
        unless current_user.password_digest.present? &&
               current_user.authenticate(params[:current_password].to_s)
          return respond_to do |format|
            format.json { render json: { error: t("account_security.erasure.password_invalid") }, status: :unprocessable_content }
            format.html { render_erasure_error(t("account_security.erasure.password_invalid")) }
          end
        end

        Gdpr::AnonymizeUserService.call(current_user)
        # Симетрично до `establish_session`: після tombstone сесія не має чого
        # ідентифікувати, а `session[:ps]` вказував би на знятий digest.
        reset_session

        respond_to do |format|
          format.json { render json: { message: t("account_security.erasure.done") }, status: :ok }
          format.html { redirect_to login_path, status: :see_other, security: t("account_security.erasure.done") }
        end
      end

      # --- ВВІМКНЕННЯ/ВИМКНЕННЯ MFA ---
      # PATCH /account_security/mfa
      def toggle_mfa
        if current_user.mfa_enabled?
          # [STEP-UP AUTH FIX]: Disabling MFA is a critical downgrade — if a
          # session is hijacked (XSS, stolen cookie) the attacker could turn
          # off the second factor silently. Require fresh proof of the
          # account password before lowering the security level. The
          # `password_digest.present?` guard stays fail-OPEN because this act is
          # reversible — the mirror of `erase_account`, where it is fail-CLOSED
          # (see there: the discriminator is reversibility, not code shape).
          if current_user.password_digest.present? &&
             !current_user.authenticate(params[:current_password].to_s)
            return respond_to do |format|
              format.json { render json: { error: t("account_security.password.current_invalid") }, status: :unprocessable_content }
              format.html { redirect_to account_security_path, status: :see_other, error: t("account_security.password.current_invalid") }
            end
          end

          current_user.update!(otp_required_for_login: false, recovery_codes: nil)
          respond_to do |format|
            format.json { render json: { message: t("account_security.mfa.disabled"), mfa_enabled: false }, status: :ok }
            format.html { redirect_to account_security_path, status: :see_other, security: t("account_security.mfa.disabled") }
          end
        else
          # [S6.21] Увімкнення йде ЛИШЕ setup-флоу (секрет + пароль і verify свіжого коду):
          # сліпе підняття прапорця тут було б поверненням заявки без механізму —
          # рівно того, що 501-гейт і закривав до появи verify-on-login.
          respond_to do |format|
            format.json { render json: { error: t("account_security.mfa_setup.use_setup_flow"), code: "mfa_setup_required" }, status: :conflict }
            format.html { redirect_to mfa_setup_path, status: :see_other }
          end
        end
      end

      # --- ЗМІНА ПАРОЛЯ ---
      # PATCH /account_security/password
      def change_password
        # 🔴 [SEC.25] Усі три відмови нижче — ВАЛІДАЦІЯ поточного сабміту, тож людина
        # лишається у формі з 422, а не летить редиректом на ту саму сторінку зі
        # стертими полями. Форма запозичена не з чужої дизайн-системи, а в сусіда:
        # `PasswordsController#update` на тій самій задачі (`too_short`/`mismatch`)
        # робив так від початку — тут була асиметрія, не задум.
        if current_user.password_digest.present? && !current_user.authenticate(params[:current_password])
          respond_to do |format|
            format.json { render json: { error: t("account_security.password.current_invalid") }, status: :unprocessable_content }
            format.html { render_password_error(t("account_security.password.current_invalid")) }
          end
          return
        end

        new_password = text_param(:new_password)
        if new_password.length < 12
          respond_to do |format|
            format.json { render json: { error: t("account_security.password.too_short_json") }, status: :unprocessable_content }
            format.html { render_password_error(t("account_security.password.too_short_flash")) }
          end
          return
        end

        if new_password != text_param(:new_password_confirmation)
          respond_to do |format|
            format.json { render json: { error: t("account_security.password.mismatch") }, status: :unprocessable_content }
            format.html { render_password_error(t("account_security.password.mismatch")) }
          end
          return
        end

        current_user.update!(password: new_password)

        # [SEC.16] Вхід, що попросив, лишається: свіжий salt-stamp і цілий рядок. Решта гасне.
        # Bearer-запит власного входу не має, тож із ним гаснуть усі.
        session[:ps] = current_user.session_salt_stamp if current_login
        current_user.sessions.where.not(id: current_login&.id).destroy_all

        respond_to do |format|
          format.json { render json: { message: t("account_security.password.updated_json") }, status: :ok }
          format.html { redirect_to account_security_path, status: :see_other, security: t("account_security.password.updated_flash") }
        end
      end

      private

      # ✅ [S6.21] 501-гейт «mfa_not_implemented» ЗНЯТО 2026-08-20 разом із появою
      # verify-on-login (`MfaChallengesController`) — рівно так, як його контракт
      # і вимагав. Увімкнення тепер має механізм і йде setup-флоу
      # (`MfaSetupsController`: секрет → QR → пароль і verify → прапорець), тож enable-гілка
      # `toggle_mfa` шле туди, а не піднімає прапорець сліпо.

      # [SEC.25] Один дім посадки для валідаційних відмов форми пароля: та сама
      # сторінка, те саме місце, 422 — дзеркало `PasswordsController#update`.
      # `status:` тут несучий, а не косметика: на `200` без редиректу Turbo
      # відповідь ВИКИДАЄ (`04_03 §2.2а`), тобто форма виглядала б мертвою.
      def render_password_error(message)
        render_dashboard(
          title: t("account_security.title"),
          component: AccountSecurity::Show.new(
            user: current_user,
            password_error: message
          ),
          status: :unprocessable_content
        )
      end

      # [SEC.18] Власна посадка, а не реюз `render_password_error`: помилка
      # мусить зʼявитись У СВОЇЙ формі. Спільний слот показав би відмову
      # стирання над полями зміни пароля — тобто в секції, якої людина не
      # чіпала, і читалась би вона як інший клас події (`04_03 §2.2б`).
      def render_erasure_error(message)
        render_dashboard(
          title: t("account_security.title"),
          component: AccountSecurity::Show.new(
            user: current_user,
            erasure_error: message
          ),
          status: :unprocessable_content
        )
      end
    end
  end
end
