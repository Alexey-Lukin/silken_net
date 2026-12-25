# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [UI.22] Гем AASM після КОЖНОГО завантаження запису перевіряє, чи не порожній стан, і для цього збирає масив назв усіх
# колонок. Потрібно це лише новому запису; `config/initializers/aasm.rb` старим перевірку знімає. Доти хук читав
# порожню колонку як початковий стан — тепер порожньою їй не дає бути схема, тож обидві половини судяться разом.
#
# Моделі беремо з дерева, а не списком: сьома з автоматом станів мусить потрапити сюди сама.
RSpec.describe AASM do
  let(:machines) do
    Rails.application.eager_load!
    ApplicationRecord.descendants.select { |m| m.include?(described_class) && !m.abstract_class? && m.table_exists? }
  end

  it "sees every model with a state machine" do
    expect(machines.map(&:name)).to include("Tree", "EwsAlert", "Gateway", "Actuator", "ActuatorCommand", "ProvisioningSession")
  end

  it "keeps every state column NOT NULL, so a loaded row never needs an initial state" do
    nullable = machines.select { |m| m.columns_hash.fetch(m.aasm.attribute_name.to_s).null }

    expect(nullable.map(&:name)).to eq([])
  end

  it "does not check the state of a loaded record" do
    machines.each do |model|
      expect_any_instance_of(model).not_to receive(:aasm_column_is_blank?)
      model.instantiate("id" => 1)
    end
  end

  it "still gives a new record its initial state" do
    wrong = machines.reject { |m| m.new.aasm.current_state == m.aasm.initial_state && m.new[m.aasm.attribute_name].present? }

    expect(wrong.map(&:name)).to eq([])
  end
end
