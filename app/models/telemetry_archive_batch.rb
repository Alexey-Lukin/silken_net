# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [E.60 Фаза 1б] Реєстр телеметрія-батчів mint-anchored архівації: один рядок =
# один archive_root (Merkle-корінь union'а lineage-вікон tx'ів одного диспатчу),
# що їде в mint(bytes32). [DOC-T.131 · W5] Пін артефакту (Pinata) і його воркер
# знято зрізом W5; рядки й корінь у мінті живуть до W1. Membership = set-once:
# tx.archive_batch_id ставиться раз, атомарно з create (root-set ≡ bind-set);
# re-dispatch реюзає stored root.
# zero32 on-chain = «без witness-клейму», derived-only — у реєстрі НІКОЛИ:
# windowless-диспатч рядка не створює; збій побудови → build_failed (NULL-root,
# reason, tx_ids-слід) БЕЗ біндингу tx (інакше set-once навічно прирік би їх
# на zero32). Авторитетне членство = tx.archive_batch_id; tx_ids = snapshot-слід.
class TelemetryArchiveBatch < ApplicationRecord
  # Дзеркало BlockchainTransaction.token_type (mint-able підмножина — cusd не мінтиться).
  enum :token_type, { carbon_coin: 0, forest_coin: 1 }, prefix: true

  # Стани `pinned`/`mismatch`/`retention_expired`/`superseded` писав пін-воркер, знятий
  # зрізом W5; enum лишається, бо рядки в цих станах можуть існувати. Новий рядок
  # народжується `pending` або `build_failed` (`Mrv::TelemetryArchiveBatchService`).
  enum :status, {
    pending: 0, pinned: 1, build_failed: 2,
    mismatch: 3, retention_expired: 4, superseded: 5
  }, prefix: true

  has_many :blockchain_transactions, foreign_key: :archive_batch_id,
           inverse_of: :archive_batch, dependent: :restrict_with_error

  validates :archive_root, format: { with: /\A[a-f0-9]{64}\z/, message: "must be a 64-char hex SHA-256" },
            allow_nil: true
  # NULL-root легальний для build_failed (слід збою) і superseded-через-abandon
  # (невиправний слід); решта станів народжуються з pending, де root уже є.
  validates :archive_root, presence: true,
            unless: -> { status_build_failed? || status_superseded? }
  validates :leaf_count, :tx_count, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :error_message, length: { maximum: 500 }, allow_nil: true
end
