# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Api
  module V1
    class SessionsController < BaseController
      # Дозволяємо доступ до входу без автентифікації
      skip_before_action :authenticate_user!, only: [ :new, :create ]

      # Захист від перебору (Brute Force): обмеження кількості спроб входу.
      #
      # 🔴 [SEC.32] Ключ — обліковий запис, а не адреса: адресу перебірник міняє безкоштовно, а контора за одним
      # NAT ділить її з людьми, які свої паролі знають. Меж дві. Тісна — на пару «запис + мережа»: тісна на сам
      # запис дала б будь-кому замкнути людину, шлючи хибні входи. Простора — на запис з усіх мереж разом; вона
      # друга, тож одна мережа вичерпати її не може.
      rate_limit to: 5, within: 1.minute, only: :create, with: :render_rate_limited,
                 name: "network", by: -> { "#{login_account_key}:#{client_network}" }
      rate_limit to: 30, within: 1.minute, only: :create, with: :render_rate_limited,
                 name: "account", by: :login_account_key

      # --- ПОРТАЛ ВХОДУ ---
      def new
        respond_to do |format|
          format.html { render_auth_page(title: I18n.t("sessions.login_title"), component: Sessions::New.new) }
        end
      end

      # --- КЛАСИЧНИЙ ВХІД (Email/Password) ---
      #
      # ✅ [S6.21] Другий фактор ЖИВИЙ: акаунт із `mfa_enabled?` після пароля НЕ
      # дістає сесії — лише pending-мітку з TTL і редирект на `/login/mfa`
      # (`MfaChallengesController`), де TOTP/recovery і завершує вхід. Сесія
      # (`session[:user_id]`) не існує до другого фактора — «наполовину зайшов»
      # не є станом.
      def create
        user = User.find_by(email_address: login_email)

        if user&.authenticate(params[:password])
          if user.mfa_enabled?
            return redirect_to_mfa_challenge(user)
          end

          establish_session(user)

          # 🔴 [I18N.3] Вітання пишеться в локалі, якою вже РЕНДЕРИТЬСЯ наступна
          # сторінка. Цей екшен іде під `skip_before_action :authenticate_user!`,
          # тож на момент `set_locale` акаунт-щабель порожній за побудовою — без
          # цього людина з `users.locale = "lv"` і браузером `en` діставала
          # латиський дашборд з англійським вітанням.
          I18n.with_locale(resolve_locale(account: user)) do
            respond_to do |format|
              format.json { render_api_login_success(user) }
              format.html { redirect_to dashboard_index_path, success: I18n.t("flash.sessions.neural_link_established") }
            end
          end
        else
          render_login_failure
        end
      end

      # --- ВИХІД (Logout) ---
      def destroy
        # Видаляємо фізичний запис сесії, якщо він існує
        current_session&.destroy

        # [SEC.16] `reset_session`, а НЕ `session[:user_id] = nil`: у cookie живуть
        # ТРИ ключі, і зняття одного лишає два. Доступу вони не дають
        # (`authenticate_user!` вимагає `:user_id`), тож це не діра, а залишковий
        # слід — і найгірший із трьох саме `:acting_org_id`: на спільному пристрої
        # в браузері лишалась організація, в контексті якої працював попередній
        # оператор. Дзеркалить `establish_session`, який робить те саме на вході
        # проти session-fixation — вихід мусить бути симетричним входу.
        reset_session

        # 🔴 [I18N.3] Дзеркало входу: тут актор ЗНИКАЄ, тож прощання не сміє їхати
        # мовою щойно знятого акаунта — сторінка логіну вже рендериться без нього.
        # `account: nil` явний, бо `current_user` лишається мемоїзованим і після
        # `reset_session`, тобто «нічого не передавати» дало б стару відповідь.
        I18n.with_locale(resolve_locale(account: nil)) do
          respond_to do |format|
            format.json { render json: { message: I18n.t("flash.sessions.logout_success") }, status: :ok }
            # 303, не 302 [UI.7]: logout приходить `button_to`-ом (DELETE), а `fetch`
            # зберігає метод на 301/302 — тобто браузер перевидавав би DELETE на
            # `/login`, де зареєстровано лише GET. Сесію на той момент уже знято.
            format.html do
              redirect_to login_path,
                          status: :see_other,
                          success: I18n.t("flash.sessions.neural_link_severed")
            end
          end
        end
      end

      private

      def current_session
        return unless current_user

        current_user.sessions.order(created_at: :desc).first
      end

      # [S6.21] `establish_session` + `render_api_login_success` живуть на предку
      # (`BaseController`) — точка входу одна на три шляхи, копій не заводимо.

      # [S6.21] Пароль пройдено, сесії ще НЕМА: pending-мітка + челендж. Мітка
      # ставиться в ЧИСТУ сесію (reset проти fixation ДО неї — інакше pending
      # їхав би в cookie, зафіксованому атакером до входу).
      def redirect_to_mfa_challenge(user)
        reset_session
        session[:mfa_pending_user_id] = user.id
        session[:mfa_pending_at] = Time.current.to_i

        respond_to do |format|
          # Bearer-флоу другого фактора не має (форма — браузерна); машинному
          # клієнту чесний 401 із кодом, а не половина входу.
          format.json { render json: { error: I18n.t("sessions.mfa_challenge.required"), code: "mfa_required" }, status: :unauthorized }
          format.html { redirect_to mfa_challenge_path, status: :see_other }
        end
      end

      # 🔴 [SEC.25] HTML-гілка тут несуча: без неї пʼять невдалих входів за хвилину
      # віддавали сирий JSON-блоб на САМІЙ сторінці входу — найвидніша неавтентифікована
      # поверхня дерева. Рендер НА МІСЦІ, а не редирект (на відміну від сиблінга
      # `PasswordsController`): та сама форма, що й у `render_login_failure` нижче —
      # статус зберігається, введений email не губиться.
      def render_rate_limited
        respond_to do |format|
          format.json { render json: { error: I18n.t("flash.sessions.rate_limited") }, status: :too_many_requests }
          format.html do
            render_auth_page(
              title: I18n.t("sessions.login_title"),
              component: Sessions::New.new(flash_alert: I18n.t("flash.sessions.rate_limited")),
              status: :too_many_requests
            )
          end
        end
      end

      def render_login_failure
        respond_to do |format|
          format.json { render json: { error: I18n.t("flash.sessions.invalid_credentials") }, status: :unauthorized }
          format.html do
            # Той самий ключ, що й у JSON-гілці двома рядками вище. Раніше тут
            # стояв окремий сирий літерал — тобто одна й та сама невдача входу
            # мала ДВА різні тексти, і лише один із них перекладався.
            render_auth_page(
              title: I18n.t("sessions.login_title"),
              component: Sessions::New.new(flash_alert: I18n.t("flash.sessions.invalid_credentials")),
              status: :unauthorized
            )
          end
        end
      end
    end
  end
end
