# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class AuditLogWorker
  include Sidekiq::Job
  # Аудит-логування — фонова операція, що не потребує оперативного виконання.
  sidekiq_options queue: "low", retry: 3

  # [DOC-T.131 · W5] Другий аргумент (прапор архіву Filecoin) знято разом із колонками архіву
  # (`RemoveW5VendorColumns`) — і відмова тут СВІДОМО гучна. Двоаргументний джоб може прийти лише
  # зі старого образу, тобто несе id СТАРОЇ бази; після перезасіву canopy ті id належать іншим
  # рядкам, а журнал append-only і хеш-зчеплений — успішний запис був би незнімним рядком із чужим
  # користувачем. ArgumentError → DeadSet, який після перезасіву не ретраять (скіл `deploy` гоча #21).
  # ⚠️ Однаргументні старі джоби несуть ту саму ваду, і арність їх не відсікає — їх знімає чистка
  # черг до старту job-ролі (`06_01 §DEPLOY-DAY`, пункт «Redis canopy переживає перезасів»).
  def perform(attrs)
    AuditLog.create!(attrs.deep_stringify_keys)
  rescue ActiveRecord::RecordInvalid => e
    Rails.logger.error "🛑 [AuditLog] Невалідний запис: #{e.message}"
  end
end
