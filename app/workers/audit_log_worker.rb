# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class AuditLogWorker
  include Sidekiq::Job
  # Аудит-логування — фонова операція, що не потребує оперативного виконання.
  sidekiq_options queue: "low", retry: 3

  # [DOC-T.131 · W5] Другий аргумент — колишній прапор архіву Filecoin, знятого зрізом W5.
  # Лишається ігнорованим один реліз: джоби, поставлені в чергу до деплою, несуть два
  # аргументи й не мусять падати на арності. Зняти разом із міграцією колонок W5 або пізніше.
  def perform(attrs, _legacy_archive_flag = nil)
    AuditLog.create!(attrs.deep_stringify_keys)
  rescue ActiveRecord::RecordInvalid => e
    Rails.logger.error "🛑 [AuditLog] Невалідний запис: #{e.message}"
  end
end
