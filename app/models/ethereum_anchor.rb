# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [BLOCKER-2] Модель для зберігання L1 Ethereum state root anchoring записів.
# Забезпечує аудит-трейл: { state_root, tx_hash, anchored_at, block_number }.
# [BLOCKER-6] Зберігає компоненти leaf0 (active_tree_count, chain_hash, anchored_at) для
# незалежної верифікації зовнішнім аудитором. [DOC-T.131] Грошових сум у якорі немає: він
# свідчить про дерева й ланцюги AuditLog, а не про емісію (`01_03 §4` ⊕ «П4 — розшивання»).
class EthereumAnchor < ApplicationRecord
  # --- СТАТУСИ ---
  enum :status, {
    pending: 0,     # State root обчислено, транзакція ще не відправлена
    sent: 1,        # Транзакція відправлена в мемпул, чекаємо підтвердження
    confirmed: 2,   # Транзакція підтверджена в L1 блоці (з достатньою глибиною проти reorg)
    failed: 3,      # storeStateRoot revert на рівні контракту, або відмова ДО мережі: гард чи вузол не взяли першої відправки
    manual_review: 4 # [ARCH.66] broadcast, але доля невідома після poll-SLA — людська звірка на etherscan
  }, prefix: true

  # --- ВАЛІДАЦІЇ ---
  validates :state_root, presence: true, uniqueness: true,
            format: { with: /\A[a-f0-9]{64}\z/, message: "must be a 64-char hex SHA-256" }
  validates :chain_hash, presence: true
  validates :anchored_at, presence: true
  validates :tx_hash, uniqueness: true, allow_nil: true,
            format: { with: /\A0x[a-fA-F0-9]{64}\z/, message: "must be a valid Ethereum tx hash" },
            if: -> { tx_hash.present? }
  # [ARCH.66 companion] manual_review НЕ вимагає tx_hash: resume-ambiguous escalate (нижче) створює
  # `:manual_review` без hash (перший broadcast досяг мережі, tx_hash втрачено у crash-вікні —
  # оператор шукає за address+nonce). Poller-шлях manual_review фактично несе tx_hash (успадкований
  # з `:sent`). Дзеркало `04_01` §EthereumAnchor: presence лише для sent/confirmed.
  validates :tx_hash, presence: true, if: -> { status_sent? || status_confirmed? }
  validates :block_number, numericality: { only_integer: true, greater_than: 0 }, allow_nil: true
  validates :gas_used, numericality: { only_integer: true, greater_than_or_equal_to: 0 }, allow_nil: true
  # [ARCH.66 companion] nonce broadcast'у — персиститься ДО transact, щоб resume ре-використав
  # той самий слот (same-nonce, не N+1). Nil доти, доки anchor не дійшов до broadcast.
  validates :nonce, numericality: { only_integer: true, greater_than_or_equal_to: 0 }, allow_nil: true
  validates :error_message, length: { maximum: 500 }, allow_nil: true
  # [ARCH.12 Фаза 1а] Лише Merkle-якір (`root_version` 1). window_from nullable — перший
  # merkle-якір = from-genesis вікно (попереднього confirmed ще не існує).
  validates :root_version, inclusion: { in: [ 1 ] }
  validates :leaf_count, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :subtree_roots, presence: true
  validates :window_to, presence: true

  # --- СКОУПИ ---
  scope :recent, -> { order(created_at: :desc) }
  scope :successful, -> { where(status: :confirmed) }
  scope :latest_confirmed, -> { status_confirmed.order(created_at: :desc).first }
  # [ARCH.66] Дзеркало `StateRootAnchor.MIN_ANCHOR_INTERVAL`: частіше контракт коренів не приймає.
  # Дім числа — контракт, рівність тримає спека моделі.
  MIN_ANCHOR_INTERVAL = 6.days

  # [S6.7 · ARCH.66] Незакінчений якір, повз який прогін не будує нового кореня:
  #   · `:pending` із `nonce` — будь-якого віку: його транзакція могла полетіти (`nonce` персиститься
  #     ДО broadcast), а з'ясовує це лише прогін, що його відновить;
  #   · `:pending` без `nonce` — лише в межах інтервалу: він не транслювався ніколи, тож далі це
  #     просто застарілий стан, і після тижнів без ключа печатати слід поточний;
  #   · `:sent` — 6 діб від трансляції: якщо вона лягла, новий корінь у цей час однаково відкотиться.
  #     Вік — за `updated_at`, як у `stuck_sent`: дослана сьогодні печатка створена ще минулого
  #     понеділка. Довше не чекаємо: зламаний поллер не сміє зупинити тижневу печатку назавжди.
  # Межа на добу коротша за період крона: доти вона йому дорівнювала, і чи побачить понеділок
  # свій минулий рядок, вирішували секунди черги.
  scope :in_flight, lambda {
    status_pending.where.not(nonce: nil)
                  .or(status_pending.where(created_at: MIN_ANCHOR_INTERVAL.ago..))
                  .or(status_sent.where(updated_at: MIN_ANCHOR_INTERVAL.ago..))
  }

  # [ARCH.66] Anchor, що завис у :sent довше за poll-SLA (RPC/gas-затримка АБО крах поллера
  # під час підтвердження). Здоровий anchor підтверджується за хвилини → у нормі порожній;
  # ненульовий = реально-завислий. Ключ = updated_at (pending→sent бампає його; sent_at-колонки
  # немає), поріг > confirmation-горизонту, щоб не сплутати живий поллер з мертвим. One-Home
  # предикат: спільний для StuckSentAnchorSweeperWorker (re-arm) і Treasury-gauge (глибина).
  STUCK_SENT_THRESHOLD = 6.hours
  scope :stuck_sent, -> { status_sent.where(updated_at: ...STUCK_SENT_THRESHOLD.ago) }

  # --- ХЕЛПЕРИ ---

  # [ARCH.12] One-Home агрегат-формули: ЄДИНЕ місце рядка-payload'а — юзають і
  # generate_state_root (leaf0), і verify нижче. Розійтись їм більше нема як.
  # Склад полів легально міняти лише до першого підтвердженого якоря (`05_04 §3`); після
  # нього зміна складу = нова версія кореня.
  def self.aggregate_payload(active_tree_count:, chain_hash:, anchored_at:)
    "#{active_tree_count}|#{chain_hash}|#{anchored_at.utc.iso8601}"
  end

  # [ARCH.122, ⚖️ founder 2026-10-24] Поле `chain_hash` агрегату — КОРІНЬ голів усіх ланцюгів
  # AuditLog, а не голова одного: доти якір брав голову ГЛОБАЛЬНО останнього рядка, тож
  # запечатував ланцюг лише організації, що писала останньою. `root_version 1` перевизначено
  # на місці — підтверджених якорів у мережах ще не було (anchorCount = 0 на Sepolia й Amoy).
  # Лист — «<organization_id|NULL>|<chain_hash>»; голови їдуть поруч у `aggregate`-клітинці
  # `subtree_roots`, тож корінь перевіряється з самого якоря, а lineage-бандл несе шлях від
  # голови своєї організації до нього.
  def self.chain_head_leaf(organization_id, chain_hash)
    "#{organization_id.nil? ? 'NULL' : organization_id}|#{chain_hash}"
  end

  # Немає жодного ланцюга — та сама мітка, що доти (`AuditLog::GENESIS_HASH`).
  def self.chain_heads_root(heads)
    MerkleTree.root(heads.map { |org, hash| chain_head_leaf(org, hash) }) || AuditLog::GENESIS_HASH
  end

  # Перевіряє, чи можна незалежно відтворити state_root зі збережених компонентів — без
  # доступу до PostgreSQL. [ARCH.12] leaf0 звіряється з агрегат-формулою, корінь
  # перераховується зі збережених subtree_roots (O(#кластерів), переживає ретеншн-дроп
  # телеметрія-партицій).
  def verify_state_root
    verify_merkle_root
  end

  # Рядок агрегату зі ЗБЕРЕЖЕНИХ колонок — його хеш і є leaf0. Публічний, бо lineage-бандл везе
  # саме його: верифікатор тоді не відтворює форматування чисел, а лише хешує рядок.
  def components_payload
    self.class.aggregate_payload(active_tree_count: active_tree_count, chain_hash: chain_hash, anchored_at: anchored_at)
  end

  # Etherscan URL для L1 транзакції. 🔴 [INF.27] Дзеркало `BlockchainTransaction#explorer_url`
  # (знято зрізом W1) з ПРОТИЛЕЖНОГО боку осі: той був зашитий у testnet і хибний уже сьогодні, цей зашитий у
  # mainnet і стає хибним у мить, коли зʼявляється testnet-слот. Ціна тут вища — цей лінк
  # їде АУДИТОРОВІ як референс якоря в `Mrv::LineageReportService`, і «transaction not found»
  # читається не як «не той чейн», а як «якоря не існує».
  def etherscan_url = Web3::Explorer.tx_url(:ethereum, tx_hash)

  # --- [ARCH.66] ГАРДОВАНІ ПЕРЕХОДИ ЖИТТЄВОГО ЦИКЛУ ---
  # Модель = plain enum (не AASM), тож idempotency тримає with_lock + status-гард: рядкове
  # блокування (SELECT…FOR UPDATE) + re-check у транзакції → перехід рівно-раз проти
  # конкурентного reconcile-re-arm / weekly-resume. `confirm!`/`mark_failed!` переходять з :sent
  # АБО :manual_review — останнє дає ГАРДОВАНИЙ людський вихід із manual_review (оператор звірив
  # tx на etherscan → console `confirm!`, без raw update_column повз валідації/аудит). `escalate!`
  # лише з :sent (не ре-ескалює вже-ескальоване). Термінальні :confirmed/:failed не відкочуються
  # (глибокий reorg вже-:confirmed = P0-подія для людини). error_message ≤500 → truncate(450).

  # storeStateRoot підтверджено on-chain (авто-поллер з :sent; оператор-console з :manual_review).
  def confirm!(block_number, gas_used)
    with_lock do
      return false unless status_sent? || status_manual_review?

      # error_message: nil — чистимо старий escalate-текст, якщо confirm приходить з :manual_review.
      update!(status: :confirmed, block_number: block_number, gas_used: gas_used, error_message: nil)
    end
  end

  # storeStateRoot revert (авто-поллер з :sent; оператор-console з :manual_review).
  def mark_failed!(reason)
    with_lock do
      return false unless status_sent? || status_manual_review?

      update!(status: :failed, error_message: reason.to_s.truncate(450))
    end
  end

  # Poll-SLA вичерпано на все ще :pending-receipt: tx у мемпулі, доля ambiguous — людська
  # звірка на etherscan; виходить з in_flight → наступний тижневий seal більше не блокується.
  def escalate_to_review!(reason)
    with_lock do
      return false unless status_sent?

      update!(status: :manual_review, error_message: reason.to_s.truncate(450))
    end
  end

  # [ARCH.66 companion] Resume-ambiguous escalate: re-broadcast застряглого `:pending` відхилено
  # нодою на same-nonce (`nonce too low` = tx замайнено / `already known` = у мемпулі) → перший
  # broadcast під цим nonce уже досяг мережі до crash, tx_hash втрачено у вікні. НЕ blind-retry
  # (N+1 неможливий — той самий слот), а людська звірка: `:pending` → `:manual_review` (tx_hash NULL,
  # оператор шукає на etherscan за address+nonce). Дзеркало money-path ambiguous-broadcast escalate.
  # Окремий від `escalate_to_review!` (той — poller-exhausted з `:sent`; цей — resume-landed з `:pending`).
  def escalate_pending_ambiguous!(reason)
    with_lock do
      return false unless status_pending?

      update!(status: :manual_review, error_message: reason.to_s.truncate(450))
    end
  end

  private

  def verify_merkle_root
    return false if subtree_roots.blank?

    heads = subtree_roots.first["chain_heads"]
    return false unless heads.is_a?(Array)

    tier2 = subtree_roots.map { |entry| entry["root"] }
    self.class.chain_heads_root(heads) == chain_hash &&
      subtree_roots.first["root"] == Digest::SHA256.hexdigest(components_payload) &&
      MerkleTree.root(tier2) == state_root
  end
end
