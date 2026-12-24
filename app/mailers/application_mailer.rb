# SPDX-License-Identifier: AGPL-3.0-or-later
class ApplicationMailer < ActionMailer::Base
  # [ARCH.60] Відправник приходить із ENV `MAIL_FROM`; дім резолву — там же, де
  # сентинел «не налаштовано» і предикат, що його читає.
  default from: Notifications::DeliveryChannels.configured_sender
  layout "mailer"

  # 🔴 [ARCH.60] Відмова зʼєднання з SMTP інакше німа: Sentry ці чотири класи виключає як шум RPC-вузлів
  # (`config/initializers/sentry.rb`), а DeadSet заговорить після 25 повторів — за двадцять діб, доки жоден лист
  # про тривогу не доходить ні до кого. Список винятків судить лише ВИНЯТКИ, тож шлемо повідомлення й кидаємо
  # далі: повтори лишаються, і щойно SMTP оживе, лист піде. Без адресата в тексті — це PII.
  # `is_a?(Class)`: `MailDeliveryJob` кличе той самий обробник удруге, вже на класі, — удруге не звітуємо.
  rescue_from "Net::OpenTimeout", "Net::ReadTimeout", "Errno::ECONNREFUSED", "Errno::ECONNRESET" do |error|
    unless is_a?(Class)
      Rails.logger.error "📮 [ARCH.60] SMTP не відповідає (#{error.class}): лист #{self.class.name}##{action_name} не пішов, повтор за Sidekiq."
      Sentry.capture_message("SMTP не відповідає (#{error.class}): листи #{self.class.name} не йдуть", level: :error)
    end
    raise error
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
