# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# Хелпер для request-специв на `IdempotentRequest`-контур (`actuators#execute`,
# `maintenance_records#create`).
module IdempotencyHelper
  # Заголовки з ключем. Явний `key:` — коли приклад доводить ПОВТОР (той самий
  # ключ двічі); за замовчуванням кожен виклик дає новий, тобто «різні запити».
  def idempotent(headers, key: SecureRandom.uuid)
    headers.merge("Idempotency-Key" => key)
  end
end

RSpec.configure do |config|
  config.include IdempotencyHelper, type: :request
end
