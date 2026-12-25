# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "aasm/persistence/active_record_persistence"

# [UI.22] Гем AASM після КОЖНОГО завантаження запису дивиться, чи не порожній стан, хоча початковий стан потрібен лише
# новому. Ціна — масив назв усіх колонок на кожен рядок: 500 дерев ≈ 8 мс процесора, без перевірки — менш як 1 мс.
#
# Порожній стан завантаженого рядка хук мовчки читав як початковий. Тепер порожнім йому не дає бути база: колонка стану
# в кожній такій моделі — NOT NULL (`spec/initializers/aasm_spec.rb` судить обидві половини разом).
AASM::Persistence::ActiveRecordPersistence::InstanceMethods.prepend(
  Module.new do
    private

    def aasm_ensure_initial_state
      super if new_record?
    end
  end
)
