# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class AlertMailer < ApplicationMailer
  # [ARCH.60 ⚖️ 2026-08-23] Лист про critical-тривогу їде ТІЄЮ Ж чергою, що й
  # рішення його надіслати. Доти `deliver_later_queue_name` не був заданий ніде,
  # тож `MailDeliveryJob` брав `ActiveJob::Base.default_queue_name` → `default`(5)
  # — тобто ланцюг ламався на останньому кроці: `AlertNotificationWorker` судить
  # про критичність у черзі `alerts`(2), фан-аут оперативних каналів їхав туди ж, а
  # ЄДИНИЙ формальний лист падав за `downlink`(4), тобто за чанками OTA-кампанії.
  # ⚫ Тим фан-аутом був Telegram, і його знято ⚖️ 2026-09-06 [ARCH.60]. Підстава
  # присуду це НЕ послаблює, а посилює: доки push не задротований [ARCH.108], лист
  # лишається ЄДИНИМ, що взагалі доходить до людини — «один із двох» став «єдиним»,
  # і повернення його в `default`(5) коштувало б тепер дорожче, ніж коштувало б тоді.
  # Обсяг тут менший за сусідів по черзі — одна відправка на сповіщення (не N на
  # стейкхолдерів), тож підняття не тисне на `critical`(3) (ремонт → закриття тривоги).
  # ⚠️ Пер-мейлерне СВІДОМО: `PasswordMailer` лишається на `default` — це UX, не
  # безпека, і піднімати його над `critical` не можна. Носій обох половин —
  # `spec/quality/activejob_queue_declaration_spec.rb`.
  self.deliver_later_queue_name = :alerts

  def critical_notification
    @alert = params[:alert]
    # 🔴 [ARCH.59] Третя ланка того ж гарда, що в обох воркерів: вони судять стан ДО постановки, а лист чекає в
    # повторах SMTP до двадцяти діб. Без нього після відновлення пошти пачка «КРИТИЧНА ТРИВОГА» приходила б про вже
    # закрите. Без виклику `mail` ActionMailer не шле нічого.
    unless @alert.status_active?
      Rails.logger.info "📮 [Notification] Алерт ##{@alert.id} уже #{@alert.status} — листа не шлю."
      return
    end

    @cluster = @alert.cluster
    @organization = @cluster.organization
    # ⚖️ [E.20, делеговано 2026-12-25] Тим самим листом їде й тривога, яку повернуло виправлення запису, — з іншою темою й
    # поясненням. Судимо в мить відправки, як і стан вище.
    @closing = @alert.withdrawn_closing

    # [I18N.1] Локаль ОРГАНІЗАЦІЇ, не користувача: лист іде на `billing_email`,
    # за яким може не стояти жоден User-запис. Усередині блоку локалізується все —
    # включно з `alert_title` і `@alert.message`, які самі резолвляться через
    # `I18n.t` у момент читання (раніше вони мовчки виходили англійськими
    # всередині українського тіла).
    in_locale_of(@organization) do
      about = { type: TreeChronicle::TextFormatter.alert_title(@alert), cluster: @cluster.name }
      mail(
        to: @organization.billing_email,
        subject: @closing ? I18n.t("alert_mailer.critical_notification.reopened_subject", **about) : default_i18n_subject(about)
      )
    end
  end
end
