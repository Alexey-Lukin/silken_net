# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [ARCH.59 · лік 3] Сторож загубленої постановки сповіщення — заміна `reliable_push` Pro (DOC-R.10).
# `EwsAlert#dispatch_notifications!` ставить `AlertNotificationWorker` після коміту і знімає
# мітку `notification_pending` лише після успішного `perform_async`; тут — активні алерти, де мітка
# лишилась: Redis відмовив у мить збереження або процес помер між комітом і постановкою. Повторний enqueue
# іде тим самим методом, тож мітка знімається тим самим кроком.
#
# Вікно міряється від `updated_at`, а постановку планує COMMIT (backend #88): `updated_at` рухає те саме
# збереження, що ставить мітку, тож він не пізніший за коміт, і запас `GRACE` покриває зовнішню транзакцію писача
# (у дереві — коротку, на один шлюз чи актуатор; виняток — `AlertDispatchService.create_fraud_alert!` у
# транзакції `InsightGeneratorService#perform`, сьогодні інертний: `detect_fraud?` віддає false). ⛔ Не від `created_at`:
# рядок, про який кажуть удруге (новий вогонь, повернена критична), давно старий, запасу не мав би зовсім, і прохід між
# його комітом і постановкою слав би другий лист. Від виконання сповіщення свіп не залежить: мітка —
# про ПОСТАНОВКУ, тож сповіщення, що чекає в черзі `alerts` за беклогом `uplink`, повтору не дістає.
#
# ⚠️ Стелі: (а) сам свіп ганяє `sidekiq-scheduler`, тобто Redis — він наздоганяє ПІСЛЯ збою, не під час;
# (б) джоба, що пішла в Redis і зникла разом із його даними, чи збій усередині `AlertNotificationWorker`
# (лист через `deliver_later` — другий похід у Redis) — поза міткою, це вісь ліку 4 (`00_07` ARCH.59);
# (в) `perform_async` пройшов, а мітка не знялась (блимання Postgres між ними чи смерть процесу) —
# свіп поставить сповіщення вдруге, тобто можливий другий лист; зворотний бік — тиша — гірший;
# (г) смерть самого свіпу німа: метрики-серцебиття в нього немає, лише лог-рядок повторних постановок.
class AlertNotificationSweepWorker
  include Sidekiq::Job
  # alerts(2): черга того сповіщення, яке він доганяє; прохід — один запит по частковому індексу.
  # `retry: 2`: ретрай нічого не дає (наступний прохід cron перечитає ті самі рядки), а перекритий
  # із ним прохід прочитав би ті самі мітки до їх зняття — другий лист. Сам cron `sidekiq-scheduler`
  # дедуплікує, тож ретрай — єдиний шлях до двох одночасних проходів.
  sidekiq_options queue: "alerts", retry: false

  GRACE = 5.minutes

  def perform
    requeued = 0
    EwsAlert.status_active.where(notification_pending: true, updated_at: ..GRACE.ago).find_each do |alert|
      alert.dispatch_notifications!
      requeued += 1
    end
    return if requeued.zero?

    Rails.logger.warn "📢 [ARCH.59] Сповіщення #{requeued} алертів поставлено повторно — первинна постановка не відбулась."
  end
end
