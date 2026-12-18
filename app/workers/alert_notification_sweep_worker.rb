# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [ARCH.59 · лік 3] Сторож загубленої постановки сповіщення — заміна `reliable_push` Pro (DOC-R.10).
# `EwsAlert#dispatch_notifications!` ставить `AlertNotificationWorker` в `after_create_commit` і знімає
# мітку `notification_pending` лише після успішного `perform_async`; тут — активні алерти, де мітка
# лишилась: Redis відмовив у мить створення або процес помер між комітом і колбеком. Повторний enqueue
# іде тим самим методом, тож мітка знімається тим самим кроком.
#
# Вікно міряється від `created_at`, а постановку планує COMMIT (backend #88): `created_at` ставить
# INSERT, тож він не пізніший за коміт, і запас `GRACE` покриває зовнішню транзакцію створювача
# (у дереві — коротку, на один шлюз чи актуатор). Від виконання сповіщення свіп не залежить: мітка —
# про ПОСТАНОВКУ, тож сповіщення, що чекає в черзі `alerts` за беклогом `uplink`, повтору не дістає.
#
# ⚠️ Стелі: (а) сам свіп ганяє `sidekiq-scheduler`, тобто Redis — він наздоганяє ПІСЛЯ збою, не під час;
# (б) джоба, що пішла в Redis і зникла разом із його даними, чи збій усередині `AlertNotificationWorker`
# (лист через `deliver_later` — другий похід у Redis) — поза міткою, це вісь ліку 4 (`00_07` ARCH.59);
# (в) `perform_async` пройшов, а `update_column` упав (блимання Postgres одразу після коміту) — свіп
# поставить сповіщення вдруге, тобто можливий другий лист; зворотний бік — тиша — гірший.
class AlertNotificationSweepWorker
  include Sidekiq::Job
  # alerts(2): черга того сповіщення, яке він доганяє; прохід — один запит по частковому індексу.
  sidekiq_options queue: "alerts", retry: 2

  GRACE = 5.minutes

  def perform
    requeued = 0
    EwsAlert.status_active.where(notification_pending: true, created_at: ..GRACE.ago).find_each do |alert|
      alert.dispatch_notifications!
      requeued += 1
    end
    return if requeued.zero?

    Rails.logger.warn "📢 [ARCH.59] Сповіщення #{requeued} алертів поставлено повторно — первинна постановка не відбулась."
  end
end
