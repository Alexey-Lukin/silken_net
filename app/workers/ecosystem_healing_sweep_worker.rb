# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [ARCH.59] Сторож загубленого зцілення — дзеркало `AlertNotificationSweepWorker`, там і стелі форми.
# `MaintenanceRecord#trigger_ecosystem_healing!` знімає мітку `healing_pending` лише після успішного
# `perform_async`; тут — записи, де вона лишилась: Redis відмовив у мить збереження або процес помер між
# комітом і колбеком. Без свіпу журнал казав би «Демонтаж», а дерево лишалось би у флоті назавжди.
#
# Вікно — від `updated_at`: мітку ставить те саме збереження, що рухає його. Дубль джоби не шкодить —
# `EcosystemHealingWorker` питає стан цілі й тривоги перед кожним кроком.
class EcosystemHealingSweepWorker
  include Sidekiq::Job
  # Черга того воркера, якого доганяє; `retry: false` — наступний прохід перечитає ті самі рядки.
  sidekiq_options queue: "critical", retry: false

  GRACE = 5.minutes

  def perform
    MaintenanceRecord.where(healing_pending: true, updated_at: ..GRACE.ago)
                     .find_each(&:trigger_ecosystem_healing!)
  end
end
