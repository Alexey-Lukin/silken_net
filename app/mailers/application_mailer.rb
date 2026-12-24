# SPDX-License-Identifier: AGPL-3.0-or-later
class ApplicationMailer < ActionMailer::Base
  # [ARCH.60] Відправник приходить із ENV `MAIL_FROM`; дім резолву — там же, де
  # сентинел «не налаштовано» і предикат, що його читає.
  default from: Notifications::DeliveryChannels.configured_sender
  layout "mailer"

  # 🔴 [ARCH.60] Збій SMTP інакше німий або балакучий: класи зʼєднання Sentry виключає як шум RPC-вузлів
  # (`config/initializers/sentry.rb`), а DeadSet заговорить після 25 повторів — за двадцять діб, доки жоден лист
  # про тривогу не доходить ні до кого; відмова ж сервера (`Net::SMTPError`, 550) несе в тексті АДРЕСАТА, тож
  # винятком туди не йде теж. Список винятків судить лише ВИНЯТКИ, тож шлемо повідомлення й кидаємо далі: повтори
  # лишаються, і щойно SMTP оживе, лист піде.
  # `is_a?(Class)`: `MailDeliveryJob` кличе той самий обробник удруге, вже на класі, — удруге не звітуємо.
  rescue_from "Net::OpenTimeout", "Net::ReadTimeout", "Errno::ECONNREFUSED", "Errno::ECONNRESET", "Errno::EHOSTUNREACH",
              "Errno::ETIMEDOUT", "SocketError", "EOFError", "OpenSSL::SSL::SSLError", "Net::SMTPError" do |error|
    unless is_a?(Class)
      Rails.logger.error "📮 [ARCH.60] SMTP (#{error.class}): лист #{self.class.name}##{action_name} не пішов, повтор за Sidekiq."
      ApplicationMailer.report_failure(error)
    end
    raise error
  end

  # Раз на клас за годину, форма `CoapGate.report_failure`: повтори одного листа — це до чотирнадцяти подій на добу, а
  # мертвий SMTP бʼє по всіх листах одразу. Гонка двох потоків Sidekiq коштує зайвої події, не пропущеної.
  # ⛔ Тексту помилки не слати: у ньому адреса людини. Код відповіді каже те саме без неї.
  FAILURE_REPORT_INTERVAL = 1.hour
  FAILURE_REPORTED_AT = {} # клас помилки => Time

  def self.report_failure(error)
    name = error.class.name
    now = Time.current
    return if FAILURE_REPORTED_AT[name] && FAILURE_REPORTED_AT[name] > now - FAILURE_REPORT_INTERVAL

    FAILURE_REPORTED_AT[name] = now
    status = error.response&.status if error.is_a?(Net::SMTPError)
    Sentry.capture_message("smtp: #{name}", level: :error, fingerprint: [ "smtp", name ], extra: { status: status, at: error.backtrace&.first })
  end

  private

  # [I18N.1] Межа доставки — ЄДИНЕ місце, де локаль отримувача ще можна дізнатись.
  #
  # Обгортка стоїть саме тут, а не біля `deliver_later`: сам метод мейлера
  # виконується вже в Sidekiq, де немає ані запиту, ані `LocaleSettable`, тож
  # `I18n.locale` там дорівнює `default_locale` завжди. А `mail()` рендерить і
  # subject, і тіло синхронно всередині блоку — отже все, що треба перекласти,
  # потрапляє під нього.
  #
  # Джерело — persisted-колонка (`users.locale` / `organizations.locale`), бо
  # cookie переходу в чергу не переживає. NULL там означає «не обрано», і тоді
  # лист чесно йде базовою локаллю.
  def in_locale_of(record, &block)
    I18n.with_locale(supported_locale_for(record), &block)
  end

  # Резолв виїхав у спільний дім, коли другим каналом із тією самою потребою став
  # Telegram (fail-safe-семантика — у коментарі модуля). ⚫ Той канал знято
  # 2026-09-06 [ARCH.60]; дім лишається спільним свідомо — він відповідав на ПОЯВУ
  # другого каналу, а не на те, що їх двоє.
  def supported_locale_for(record)
    Notifications::RecipientLocale.for(record)
  end
end
