# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# = ===================================================================
# 📜 CONTRACT TERMINATION SERVICE (Дострокове розірвання контракту)
# = ===================================================================
# Виконує дострокове розірвання NaasContract за Опцією 1 MSA
# (`protocols/legal/msa_skeleton.md §B.6.3`, ⚖️ founder 2026-08-29):
# передоплачена послуга НЕ повертається, early-exit-fee не існує — термінація
# це cancel, і нічого не спалюється (форфейтуру знято зрізом W2, ⚖️ founder
# 2026-12-03, Q1-(А)). Розрахунок refund/fee ЗНЯТО [BIZ.22, ⚖️ 2026-08-30]:
# redemption-механіка суперечила підписуваному документу (F5/F6).
#
# Вилучено з NaasContract#terminate_early! для дотримання
# принципу "тонка модель" (Thin Model) та Single Responsibility.
#
# Використання:
#   ContractTerminationService.call(naas_contract)  # => true
class ContractTerminationService < ApplicationService
  def initialize(naas_contract)
    @contract = naas_contract
  end

  def perform
    validate_termination!

    @contract.transaction do
      @contract.update!(status: :cancelled, cancelled_at: Time.current)

      # Формулювання — з дому присуду (`msa_skeleton §B.6.3`, ⚖️ founder 2026-08-29):
      # Опція 1 має ДВІ половини, і лог доти називав лише одну. ⛔ Обидві пишемо
      # УКРАЇНСЬКОЮ, без англійського терміна: `offering_lexicon_check` не вміє
      # читати заперечення, тож рядок, який плату ЗАПЕРЕЧУЄ, червонів би так само,
      # як той, що її обіцяє (оголошена стеля (6) у шапці гейта).
      Rails.logger.info "📜 [NaasContract] Контракт ##{@contract.id} розірвано достроково " \
                        "(Опція 1: сплачені Service Fee за поточний Service Term не повертаються, " \
                        "плати за дострокове розірвання немає)."
    end

    true
  end

  private

  def validate_termination!
    raise "🛑 [NaasContract] Контракт не активний. Розірвання неможливе." unless @contract.status_active?

    min_days = (@contract.min_days_before_exit || 0).to_i
    elapsed = (Time.current.utc.to_date - @contract.start_date.to_date).to_i
    if min_days.positive? && elapsed < min_days
      raise "🛑 [NaasContract] Мінімальний термін до розірвання: #{min_days} днів (пройшло: #{elapsed})."
    end
  end
end
