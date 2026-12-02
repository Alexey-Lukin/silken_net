# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class NaasContract < ApplicationRecord
  include AASM
  include Auditable

  # --- ЗВ'ЯЗКИ ---
  belongs_to :organization
  belongs_to :cluster


  # --- СТАТУСИ (The Lifecycle of Trust) ---
  enum :status, {
    draft: 0,      # Підготовка, очікування оплати послуги замовником
    active: 1,     # Контракт у силі (емісія SCC статусу договору НЕ читає — гейт дерево+KYC+баланс)
    fulfilled: 2,  # Успішне завершення (Audit pass)
    breached: 3,   # ПОРУШЕНО (Slashing Protocol активовано)
    cancelled: 4   # Достроково розірвано замовником (Early Exit)
  }, prefix: true

  # =========================================================================
  # ЖИТТЄВИЙ ЦИКЛ КОНТРАКТУ (AASM State Machine)
  # =========================================================================
  # [ARCH.57] Кожна зміна статусу контракту → tamper-evident audit-ланцюг. Хук на
  # saved_change_to_status?, НЕ на AASM after_all_transitions: prod-шляхи ставлять
  # статус raw enum-write'ом (breach у BlockchainBurningService, cancel у
  # ContractTerminationService — обидва update!), який AASM-хук не бачить.
  after_update_commit :record_contract_audit_trail, if: :saved_change_to_status?

  aasm column: :status, enum: true, whiny_persistence: true do
    state :draft, initial: true
    state :active
    state :fulfilled
    state :breached
    state :cancelled

    # Активація контракту (після підтвердження оплати)
    event :activate do
      transitions from: :draft, to: :active
    end

    # Успішне завершення контракту (Audit pass)
    event :fulfill do
      transitions from: :active, to: :fulfilled
    end

    # Порушення контракту (Slashing Protocol)
    event :breach do
      transitions from: :active, to: :breached
    end

    # Дострокове розірвання замовником (Early Exit)
    event :cancel do
      transitions from: [ :draft, :active ], to: :cancelled
    end
  end

  # ⊕ [DOC-T.131 · W3] Корпоративну страхову премію (5 % від `total_service_fee`, частка
  # форестера 95 %, агрегат для звіту) знято зрізом W3 2026-12-02 (⚖️ «П4 — W3», Р2): це була
  # звітна величина без руху грошей і без страхового продукту, за який її нібито сплачено.

  # --- ВАЛІДАЦІЇ ---
  validates :total_service_fee, presence: true, numericality: { greater_than: 0 }
  validates :start_date, :end_date, presence: true
  validate :end_date_after_start_date

  # --- CANCELLATION TERMS (JSONB Accessors) ---
  # cancellation_terms: { "early_exit_fee_percent" => 15, "burn_accrued_points" => true, "min_days_before_exit" => 30 }
  # ⚠️ [SLASH-1] `burn_accrued_points` — ІСТОРИЧНА назва: виконавець палить SCC-МОНЕТИ
  # (`BlockchainTransaction.net_minted_supply(:carbon_coin)` КЛАСТЕРА, `contractual: true`
  # → damage_ratio 1.0), не бали. Одиниця не видна з імені прапорця — `CLAUDE.md §6`.
  # Саме ІМʼЯ не чіпаємо: це JSONB-ключ ДАНИХ, тож перейменування = міграція рядків плюс
  # канон-доми й спек-сайти. ⛔ Підстава — ПОРЯДОК величини роботи, НЕ лічба домів (вона
  # дрейфує); дім won't-do з повною підставою — `04_01`, картка `NaasContract`,
  # рядок таблиці `cancellation_terms` (це РЯДОК, не секція — §-рефа тут не існує).
  store_accessor :cancellation_terms, :early_exit_fee_percent, :burn_accrued_points, :min_days_before_exit

  # --- СКОУПИ ---
  # [СИНХРОНІЗОВАНО]: Уніфікована назва для системної єдності
  scope :active, -> { status_active }

  # [ВИПРАВЛЕНО]: Фінансовий дедлайн.
  # Контракт активний до останньої секунди вказаного дня.
  # [UTC Anchor]: Фіксований UTC-якір для детермінованості глобального арбітражу.
  scope :pending_completion, -> { active.where("end_date < ?", Time.current.utc.to_date) }

  # =========================================================================
  # THE SLASHING PROTOCOL (D-MRV Арбітраж)
  # =========================================================================

  # Делегує перевірку здоров'я кластера до ContractHealthCheckService.
  # [Cluster TZ]: Використовує часовий пояс кластера для детермінованості арбітражу.
  def check_cluster_health!(target_date = AiInsight.reporting_date)
    ContractHealthCheckService.call(self, target_date)
  end

  # =========================================================================
  # EARLY TERMINATION (Дострокове розірвання контракту)
  # =========================================================================

  # ⛔ [BIZ.22, ⚖️ 2026-08-30 — делеговано] `calculate_early_exit_fee` і
  # `calculate_prorated_refund` ЗНЯТО: Опція 1 MSA (`protocols/legal/msa_skeleton.md
  # §B.6.3`, ⚖️ founder 2026-08-29) — передоплачена послуга НЕ повертається,
  # early-exit-fee немає ВЗАГАЛІ. Обидва методи реалізовували bond/fund
  # redemption-механіку (securities-review F5/F6), яку продукт відкинув; код
  # знято, бо as-built fact-pattern читається аудитором ПО ДЕРЕВУ, а не по
  # досяжності. Термінація за Опцією 1 = cancel + опційна погоджена форфейтура
  # (`burn_accrued_points`) — її несе ContractTerminationService. Ключ
  # `early_exit_fee_percent` у `cancellation_terms` лишається ДАНИМИ (історичні
  # записи; вʼю рендерить із запису — ARCH.84). Відновлення форми = git.

  # Дострокове розірвання контракту — делегує до ContractTerminationService.
  def terminate_early!
    ContractTerminationService.call(self)
  end

  # [UI.10] `current_yield_performance` ЗНЯТО 2026-08-14 (присуд власника).
  # Він ділив `emitted_tokens` (SCC) на `total_service_fee` (USD за послугу,
  # `00_04 §5`) і подавав частку відсотком, а `.clamp(0, 100)` маскував те, що
  # величина не міряє нічого: у чисельника й знаменника різні одиниці. Датчик,
  # який він живив, стояв під підписом «Cluster Health» — тобто чужа величина
  # під чужим підписом. Колонку знято цілком, а не перецілено: здоровʼя кластера
  # вже має два чесні доми (агрегат у герої `Contracts::Index`, per-contract
  # `backing_asset` у `contracts#show`), тож третій був би новою поверхнею
  # заради виправдання колонки. Заразом закривається `securities_review.md` F7
  # («yield» = мова доходу на інвестицію → Howey prong 3).

  # [UI.8] `active_threats?` знято 2026-08-16 — питання «чи є загрози в кластері»
  # має ОДИН дім, `Cluster#active_threats?` (лише critical, канон `04_01 §Cluster`).
  # Цей двійник ніколи не мав UI-споживача: контролер завів `methods: [:active_threats?]`
  # разом із коментарем про «червоний вогник у списку» за ТИЖДЕНЬ до того, як метод
  # зʼявився на моделі, і метод приїхав латкою під виклик, що падав. Ширший поріг
  # (будь-яка severity) звідти й походить — його не обирали.

  private

  # [ARCH.57] Імена state-based (raw update!-шляхи breach/cancel не мають AASM-події).
  def record_contract_audit_trail
    from, to = saved_change_to_status
    record_audit_trail!(
      action: "naas_contract_to_#{to}",
      organization_id: organization_id,
      metadata: {
        from: from.to_s, to: to.to_s,
        cluster_id: cluster_id, total_service_fee: total_service_fee.to_s
      }
    )
  end

  def end_date_after_start_date
    return if end_date.blank? || start_date.blank?
    errors.add(:end_date, :must_be_after_start) if end_date < start_date
  end
end
