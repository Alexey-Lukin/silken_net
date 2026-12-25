# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [INF.22] Схему мігрує старт web-контейнера (`bin/docker-entrypoint`), і обірвану міграцію рукою ніхто не добиває:
# контейнер лише стартує наново. CONCURRENTLY рветься на два лади, і повтор мусить пережити обидва.
RSpec.describe "StrongMigrations initializer" do # rubocop:disable RSpec/DescribeClass
  self.use_transactional_tests = false # у транзакції CONCURRENTLY не працює

  let(:connection) { ActiveRecord::Base.connection }

  around do |example|
    verbose, ActiveRecord::Migration.verbose = ActiveRecord::Migration.verbose, false
    example.run
  ensure
    ActiveRecord::Migration.verbose = verbose
    connection.reset! # міграція лишає сесії свої таймаути
  end

  # Чужа транзакція, довша за `lock_timeout`, або дубль у даних: імʼя вже зайняте, а індекс недобудований.
  describe "індекс, на якому міграція впала" do
    let(:migration) do
      Class.new(ActiveRecord::Migration[8.1]) do
        disable_ddl_transaction!

        def change
          add_index :interrupted_indexes, :a, unique: true, algorithm: :concurrently, if_not_exists: true
        end
      end
    end

    before { connection.create_table(:interrupted_indexes, force: true) { |t| t.integer :a } }
    after { connection.drop_table(:interrupted_indexes) }

    it "повтор будує наново, а не видає за готовий" do
      connection.execute("INSERT INTO interrupted_indexes (a) VALUES (1), (1)")
      expect { migration.new.migrate(:up) }.to raise_error(ActiveRecord::RecordNotUnique)
      connection.execute("TRUNCATE interrupted_indexes")

      expect { migration.new.migrate(:up) }
        .to change { connection.indexes(:interrupted_indexes).sole.valid? }.from(false).to(true)
    end
  end

  # `SET NOT NULL` не дочекався чужої транзакції: обмеження вже чинне, а прибрати його міграція не встигла.
  describe "обмеження, яке обірвана міграція лишила чинним" do
    before { connection.execute("ALTER TABLE trees ADD CONSTRAINT trees_status_present CHECK (status IS NOT NULL)") }
    after { connection.execute("ALTER TABLE trees DROP CONSTRAINT IF EXISTS trees_status_present") }

    it "повтору не спиняє й прибирається" do
      require Rails.root.glob("db/migrate/*_forbid_empty_states.rb").sole

      expect { ForbidEmptyStates.new.migrate(:up) }
        .to change { connection.check_constraint_exists?(:trees, name: "trees_status_present") }.from(true).to(false)
    end
  end

  # Контейнер убито посеред побудови: сервер бази індекс добудовує, а версію в `schema_migrations` записати вже нікому.
  # Тестова база для цих міграцій саме така.
  describe "індекс, який сервер добудував без міграції" do
    %w[index_ews_alerts_on_notification_pending index_maintenance_records_on_healing_pending
       add_submission_key_to_maintenance_records].each do |name|
      it "не заважає повторити #{name}" do
        require Rails.root.glob("db/migrate/*_#{name}.rb").sole

        expect { name.camelize.constantize.new.migrate(:up) }.not_to raise_error
      end
    end
  end
end
