# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# Міграції жене entrypoint web-контейнера, а Docker перезапускає його сам, тож повтор після обриву йде раніше за людину.
# Обірваний `CREATE INDEX CONCURRENTLY` лишає негодящий індекс під тим самим іменем: без перемикача кожен наступний
# деплой падав би на «already exists», доки хтось не зніме його з psql.
RSpec.describe StrongMigrations do
  # `concurrently` поза транзакцією, тож транзакція прикладу тут заважала б.
  self.use_transactional_tests = false

  let(:connection) { ActiveRecord::Base.lease_connection }
  let(:migration) do
    Class.new(ActiveRecord::Migration[8.1]) do
      disable_ddl_transaction!

      def change = add_index(:index_probes, :key, unique: true, algorithm: :concurrently)
    end
  end

  before do
    connection.create_table(:index_probes) { |t| t.integer :key }
    connection.execute("INSERT INTO index_probes (key) VALUES (1), (1)")
  end

  after do
    connection.drop_table(:index_probes)
    connection.reset! # гем ставить сесії власні таймаути
  end

  def run_migration
    ActiveRecord::Migration.suppress_messages { migration.new("Probe", 9999_12_31_00_00_00).migrate(:up) }
  end

  it "rebuilds an index whose first run was cut short, with nobody in between" do
    expect { run_migration }.to raise_error(ActiveRecord::RecordNotUnique)
    expect(connection.indexes(:index_probes)).to contain_exactly(have_attributes(valid: false))
    connection.execute("DELETE FROM index_probes WHERE id = 2")

    run_migration

    expect(connection.indexes(:index_probes)).to contain_exactly(have_attributes(valid: true, unique: true))
  end
end
