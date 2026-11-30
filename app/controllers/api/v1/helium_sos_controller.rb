# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Api
  module V1
    # [ARCH.34 L3] Helium SOS — «крик» Королеви через чужі hotspot'и, коли
    # впали ВСІ власні uplink'и (Starlink/LTE + Q2Q). Дзеркальний до
    # queen_offline (там Rails детектить ТИШУ, тут Королева ще жива і
    # КРИЧИТЬ). Транспорт: LoRaWAN → Helium LNS → HTTP Integration webhook
    # сюди. Канон: 06_08 §1.2 L3 (wire 12B) + 02_05 §6.1.
    #
    # Auth: публічний POST + HMAC-SHA256 над сирим тілом у заголовку +
    # fail-closed без секрета в проді + Rack::Attack throttle. Тонкий контролер: розбір/алерт — у воркері
    # (черга alerts — SOS і Є алерт).
    class HeliumSosController < BaseController
      # Helium Console webhook — machine-to-machine, без сесії користувача.
      skip_before_action :authenticate_user!

      # 🔴 [SEC.30] Зняти `authenticate_user!` — ПОЛОВИНА роботи: `protect_from_forgery
      # with: :exception` (BaseController) лишає `verify_authenticity_token` у ланцюгу,
      # а `handle_unverified_request` пропускає ЛИШЕ Bearer. Вебхук несе HMAC-заголовок,
      # не Bearer і не CSRF-токен, тож без цього рядка SOS-крик Королеви падав
      # `InvalidAuthenticityToken` → 500 ще ДО HMAC-перевірки — канал, який існує рівно
      # для випадку «впали ВСІ інші uplink'и», був мертвий саме в проді. CSRF стереже
      # ambient authority (cookie), якої тут немає за побудовою: автентифікація
      # криптографічна й у тілі запиту.
      # ⚠️ Сюїта сліпа СТРУКТУРНО — `config/environments/test.rb` вимикає
      # `allow_forgery_protection`, тобто рівно той прапорець, що створює дефект; пін
      # мусить УВІМКНУТИ прапорець сам → `spec/requests/api/v1/csrf_machine_contour_spec.rb`.
      skip_forgery_protection

      before_action :verify_helium_signature!

      # POST /api/v1/telemetry/helium
      # Тіло (Helium Console HTTP Integration JSON): dev_eui (hex),
      # payload (base64 від 12B SOS-кадру), reported_at (ms epoch) — решту
      # полів Console'а ігноруємо (YAGNI до живої інтеграції).
      def create
        dev_eui = params[:dev_eui].presence || params[:devEUI].presence
        payload = params[:payload].presence

        if dev_eui.blank? || payload.blank?
          # [INF.26] Контролерна відмова МУСИТЬ лічитись: до 2026-08-30 обидві
          # (params + auth) були невидимі метриці, тож misconfig Console'а
          # вбивав SOS-канал тихо — при нулі кадрів у панелі.
          SilkenNet::Metrics::HELIUM_SOS_RECEIVED_TOTAL.increment(labels: { outcome: "rejected_params" })
          return render json: { error: "dev_eui and payload are required" },
                        status: :unprocessable_content
        end

        HeliumSosWorker.perform_async(dev_eui.to_s, payload.to_s,
                                      params[:reported_at].presence)
        head :accepted
      end

      private

      # HMAC-SHA256(raw_body, HELIUM_WEBHOOK_SECRET) у X-Helium-Signature —
      # Console шле кастомний заголовок зі спільним секретом. Життєвий цикл
      # секрета (SEC.5): відсутній → dev/test пропуск з попередженням; у проді
      # чи під WEB3_STRICT_MODE — SecurityError (endpoint без HMAC не живе в prod).
      def verify_helium_signature!
        hmac_secret = ENV["HELIUM_WEBHOOK_SECRET"]

        if hmac_secret.blank?
          # [SEC.5]: fail-closed і в prod (не лише під прапором) — SOS-endpoint
          # без HMAC не сміє жити, якщо WEB3_STRICT_MODE забули виставити.
          if ENV["WEB3_STRICT_MODE"] == "true" || Rails.env.production?
            raise SecurityError,
                  "HELIUM_WEBHOOK_SECRET обов'язковий у production / WEB3_STRICT_MODE. " \
                  "Helium SOS endpoint незахищений без HMAC верифікації."
          end

          Rails.logger.warn "⚠️ [Helium Security] HELIUM_WEBHOOK_SECRET не встановлено " \
                            "(dev/test — bypass із попередженням)."
          return
        end

        signature = request.headers["X-Helium-Signature"]

        if signature.blank?
          # [INF.26] Відбитий кадр лічиться (rejected_auth): ротація
          # HELIUM_WEBHOOK_SECRET без синхронізації Console інакше глушила б
          # SOS-канал НЕВІДРІЗНИМО від «жодна Королева не кричить» — а канал
          # існує рівно для катастрофи.
          SilkenNet::Metrics::HELIUM_SOS_RECEIVED_TOTAL.increment(labels: { outcome: "rejected_auth" })
          render json: { error: "Missing X-Helium-Signature header" }, status: :unauthorized
          return
        end

        expected = OpenSSL::HMAC.hexdigest("SHA256", hmac_secret, request.raw_post)

        unless ActiveSupport::SecurityUtils.secure_compare(expected, signature.to_s)
          Rails.logger.error "🚨 [Helium Security] Невалідний HMAC-підпис SOS-webhook'а."
          SilkenNet::Metrics::HELIUM_SOS_RECEIVED_TOTAL.increment(labels: { outcome: "rejected_auth" })
          render json: { error: "Invalid signature" }, status: :unauthorized
        end
      end
    end
  end
end
