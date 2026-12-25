# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Gdpr::DataExportService do
  let(:organization) { create(:organization) }
  let(:user) do
    create(:user, :forester,
           organization: organization,
           first_name: "Оксана", last_name: "Вернидуб",
           locale: "uk")
  end

  describe "#perform" do
    subject(:export) { described_class.call(user) }

    it "carries the subject's core PII row" do
      expect(export[:user]).to include(
        email_address: user.email_address,
        first_name: "Оксана",
        last_name: "Вернидуб",
        locale: "uk",
        organization_name: organization.name
      )
    end

    # 🔴 Негативна половина НЕСУЧА: DSAR віддає дані ПРО особу, ніколи секрети
    # автентифікації — їх поява в експорті була б новою витіковою поверхнею.
    it "never exports credentials in any section" do
      json = JSON.generate(export)
      expect(json).not_to include("password_digest")
      expect(json).not_to include("otp_secret")
      expect(json).not_to include("recovery_codes")
      expect(json).not_to include("access_token")
      expect(json).not_to include("refresh_token")
    end

    it "includes the login trail from sessions" do
      user.sessions.create!(ip_address: "203.0.113.7", user_agent: "FieldTablet/1.0")

      trail = described_class.call(user)[:sessions]
      expect(trail.size).to eq(1)
      expect(trail.first).to include(ip_address: "203.0.113.7", user_agent: "FieldTablet/1.0")
    end

    # [SEC.18 форма B] ip/ua лежать шифротекстом, тож віддача мусить іти ЧИТАЧЕМ.
    # `user.reload` несучий: ключ народжує інстанс, який `AuditLog` вантажить сам
    # (`user_id:`), а цей — старший — тримав би `nil` у памʼяті.
    it "includes audit rows where the subject is the actor, ip/ua decrypted" do
      AuditLog.create!(
        user_id: user.id, organization_id: organization.id,
        action: "acting_organization_switched",
        auditable_type: "Organization", auditable_id: organization.id,
        ip_address: "198.51.100.4", user_agent: "Chrome", metadata: {}
      )

      export = described_class.call(user.reload)
      audit = export[:audit_trail]
      expect(audit.size).to eq(1)
      expect(audit.first).to include(
        action: "acting_organization_switched", ip_address: "198.51.100.4", user_agent: "Chrome"
      )
      # Ключ — секрет стирання, не дані про особу: у DSAR він не їде.
      expect(JSON.generate(export)).not_to include(user.audit_pii_key)
    end

    it "exports the erased audit ip/user_agent as null once the subject key is gone" do
      AuditLog.create!(
        user_id: user.id, organization_id: organization.id,
        action: "acting_organization_switched",
        auditable_type: "Organization", auditable_id: organization.id,
        ip_address: "198.51.100.4", user_agent: "Chrome", metadata: {}
      )
      user.update_column(:audit_pii_key, nil)

      audit = described_class.call(user.reload)[:audit_trail]
      expect(audit.first).to include(ip_address: nil, user_agent: nil)
    end

    it "includes authored maintenance records with photo METADATA only" do
      cluster = create(:cluster, organization: organization)
      tree = create(:tree, cluster: cluster)
      record = create(:maintenance_record, maintainable: tree, user: user,
                                           action_type: :inspection, performed_at: 2.days.ago,
                                           notes: "Планова інспекція анкера завершена штатно.")
      record.photos.attach(
        io: StringIO.new("fake-jpeg-bytes"), filename: "evidence.jpg", content_type: "image/jpeg"
      )

      records = described_class.call(user)[:maintenance_records]
      expect(records.size).to eq(1)
      expect(records.first[:photos].first).to include(filename: "evidence.jpg", content_type: "image/jpeg")
      expect(JSON.generate(records)).not_to include("fake-jpeg-bytes")
    end

    describe "сліди людини поза її власними рядками" do
      let(:colleague) { create(:user, :forester, organization: organization, first_name: "Чужа", last_name: "Людина") }
      let(:tree)      { create(:tree, cluster: create(:cluster, organization: organization)) }

      it "віддає координати, години, вартість і час другого підпису власного запису, а хто підписав — ні" do
        create(:maintenance_record, maintainable: tree, user: user, action_type: :inspection, notes: "Огляд без зауважень, усе гаразд.",
                                    latitude: 49.4285, longitude: 32.062, labor_hours: 1.5, parts_cost: 120,
                                    attested_by_id: colleague.id, attested_at: Time.utc(2026, 12, 1, 9))

        record = export[:maintenance_records].sole
        expect(record).to include(latitude: 49.4285, longitude: 32.062, labor_hours: 1.5, parts_cost: 120,
                                  attested_at: "2026-12-01T09:00:00Z")
        expect(record.keys).not_to include(:attested_by_id, :edited_by_ids)
        expect(JSON.generate(export)).not_to include("Чужа")
      end

      it "про чужий запис, який людина засвідчила чи правила, каже факт і час, а змісту автора не несе" do
        signed = create(:maintenance_record, maintainable: tree, user: colleague, action_type: :inspection, performed_at: 3.days.ago,
                                             notes: "Нотатка чужої людини, не ваша.", attested_by_id: user.id,
                                             attested_at: Time.utc(2026, 12, 2, 10))
        edited = create(:maintenance_record, maintainable: tree, user: colleague, action_type: :inspection, performed_at: 2.days.ago,
                                             notes: "Ще одна нотатка чужої людини.", edited_by_ids: [ user.id ])
        edited.update_column(:performed_at, nil) # колонка nullable без backstop, як і у власних записах
        create(:maintenance_record, maintainable: tree, user: colleague, action_type: :inspection)

        expect(export[:records_of_others]).to match([
          a_hash_including(id: signed.id, edited_by_you: false, attested_by_you_at: "2026-12-02T10:00:00Z"),
          a_hash_including(id: edited.id, performed_at: nil, edited_by_you: true, attested_by_you_at: nil)
        ])
        expect(JSON.generate(export)).not_to include("чужої людини")
      end

      it "віддає тривоги, які людина взяла чи закрила, разом із її нотаткою" do
        taken  = create(:ews_alert, tree: tree, cluster: tree.cluster).tap { |alert| alert.claim!(user) }
        closed = create(:ews_alert, :fire, tree: tree, cluster: tree.cluster).tap { |alert| alert.resolve!(user: user, notes: "Дим із мангала.") }
        create(:ews_alert, tree: create(:tree), assigned_to_id: colleague.id, assigned_at: Time.current)

        expect(export[:alerts]).to contain_exactly(
          a_hash_including(id: taken.id, taken_at: a_kind_of(String), closed_at: nil, closing_note: nil),
          a_hash_including(id: closed.id, taken_at: nil, closed_at: a_kind_of(String), closing_note: "Дим із мангала.")
        )
      end

      it "нотатку колеги, що закрив узяту людиною тривогу, не віддає" do
        alert = create(:ews_alert, tree: tree, cluster: tree.cluster)
        alert.claim!(user)
        alert.resolve!(user: colleague, notes: "Слова колеги.")

        expect(export[:alerts].sole).to include(closed_at: nil, closing_note: nil)
      end

      it "віддає команди, які людина дала пристроям, зі змістом і тривалістю" do
        create(:actuator_command, user: user, command_payload: "OPEN", duration_seconds: 90)
        create(:actuator_command, user: colleague)

        expect(export[:device_commands].sole).to include(command: "OPEN", duration_seconds: 90, status: "issued")
      end

      it "віддає прошивання — і ті, що людина вела, і ті, що погодила другим підписом" do
        led      = create(:provisioning_session, operator: user, supervisor: nil)
        approved = create(:provisioning_session, :supervisor_approved, supervisor: user, completed_at: Time.current)
        create(:provisioning_session)

        expect(export[:flashing_sessions]).to match([
          a_hash_including(id: led.id, your_role: "operator", state: "pending", approved_at: nil),
          a_hash_including(id: approved.id, your_role: "supervisor", approved_at: a_kind_of(String))
        ])
      end

      it "віддає рядки журналу про людину, де діяли не вона, — без того, хто діяв" do
        AuditLog.create!(user_id: colleague.id, organization_id: organization.id, action: "user_role_changed",
                         auditable_type: "User", auditable_id: user.id, metadata: { from: "investor", to: "forester" },
                         ip_address: "192.0.2.55", user_agent: "ColleagueBrowser")

        expect(export[:audit_trail]).to be_empty
        expect(export[:audit_trail_about_you].sole)
          .to match(action: "user_role_changed", metadata: { "from" => "investor", "to" => "forester" }, created_at: a_kind_of(String))
      end

      it "номера погоджувача, який журнал прошивання тримає в metadata, не віддає" do
        AuditLog.create!(user_id: user.id, organization_id: organization.id, action: "factory_flash", auditable_type: nil,
                         metadata: { device_uid: "DEVICE-1", operator_id: user.id, supervisor_id: colleague.id })

        expect(export[:audit_trail].sole[:metadata]).to eq("device_uid" => "DEVICE-1", "operator_id" => user.id)
      end

      it "віддає час останнього коду 2FA" do
        user.update_column(:otp_last_used_at, Time.utc(2026, 12, 3, 8))

        expect(export[:user]).to include(otp_last_used_at: "2026-12-03T08:00:00Z")
      end
    end

    # Гілковий хвіст nullable-поля: org відсутня (анонімізований сусід/безорговий
    # актор) — `&.` живий, не декоративний.
    it "serializes a user without an organization" do
      orgless = create(:user, organization: nil)

      export = described_class.call(orgless)

      expect(export[:user][:organization_name]).to be_nil
    end

    it "serializes a maintenance record whose performed_at bypassed validations" do
      cluster = create(:cluster, organization: organization)
      tree = create(:tree, cluster: cluster)
      record = build(:maintenance_record, maintainable: tree, user: user,
                                          action_type: :inspection, performed_at: nil,
                                          notes: "Рядок повз валідації — nullable без backstop.")
      record.save!(validate: false)

      expect(described_class.call(user)[:maintenance_records].first[:performed_at]).to be_nil
    end

    it "does not leak another subject's data" do
      stranger = create(:user, organization: organization, email_address: "stranger@example.com")
      stranger.sessions.create!(ip_address: "192.0.2.99", user_agent: "OtherBrowser")

      json = JSON.generate(export)
      expect(json).not_to include("stranger@example.com")
      expect(json).not_to include("192.0.2.99")
    end
  end

  # 🔴 Дериваційний ліхтар (§Guard-craft #57-клас): нова PII-колонка `users`
  # мусить УПАСТИ тут, доки її не внесено або в експорт, або в оголошені
  # виключення — інакше DSAR тихо відстає від схеми. Той самий іменний патерн,
  # що в `pii_register_spec` (реєстр стереже ДОКУМЕНТАЦІЮ, цей гейт — ВІДДАЧУ).
  describe "schema parity" do
    # Метод, не константа: describe-блок не є неймспейсом (LeakyConstantDeclaration).
    def pii_pattern
      /email|phone|first_name|last_name|full_name|telegram|push_token|ip_address|
       user_agent|recovery_codes|passport|birth|national_id|passw/xi
    end

    # Креденшели — свідомо НЕ віддаються (докблок сервісу); кожен новий запис
    # тут вимагає тієї самої підстави.
    def declared_credentials = %w[password_digest recovery_codes]

    it "exports (or declares) every PII-named column of users" do
      pii_columns = User.column_names.grep(pii_pattern)
      expect(pii_columns).not_to be_empty # ліхтар популяції

      exported_keys = described_class.call(user)[:user].keys.map(&:to_s)
      unaccounted = pii_columns - exported_keys - declared_credentials
      expect(unaccounted).to be_empty,
        "PII-колонки users поза DSAR-експортом і поза оголошеними виключеннями: #{unaccounted.inspect}"
    end

    # Людину впізнають не лише за іменем колонки: кожен зовнішній ключ на `users` — її слід. Новий без місця тут означає,
    # що база памʼятає про людину те, чого кнопка «мої дані» не віддасть.
    it "кожен зовнішній ключ на users має свій розділ" do
      connection = ActiveRecord::Base.connection
      traces = connection.tables.flat_map do |table|
        connection.foreign_keys(table).select { |key| key.to_table == "users" }.map { |key| "#{table}.#{key.column}" }
      end

      expect(traces).to match_array(section_of.keys)
    end

    it "і цей розділ справді читає той ключ" do
      tree = create(:tree, cluster: create(:cluster, organization: organization))
      user.sessions.create!(ip_address: "203.0.113.7", user_agent: "FieldTablet/1.0")
      AuditLog.create!(user_id: user.id, organization_id: organization.id, action: "acting_organization_switched", metadata: {})
      create(:maintenance_record, maintainable: tree, user: user, action_type: :inspection)
      create(:maintenance_record, maintainable: tree, action_type: :inspection, attested_by_id: user.id, attested_at: Time.current)
      create(:ews_alert, tree: tree, cluster: tree.cluster, assigned_to_id: user.id, assigned_at: Time.current)
      create(:actuator_command, user: user)
      create(:provisioning_session, operator: user)
      SystemParameter.create!(key: "dsar_probe", value: "1", updated_by: user)

      expect(described_class.call(user.reload).values_at(*section_of.values.uniq)).to all(be_present)
    end

    def section_of
      {
        "sessions.user_id" => :sessions,
        "audit_logs.user_id" => :audit_trail,
        "system_parameters.updated_by_id" => :system_parameters,
        "maintenance_records.user_id" => :maintenance_records,
        "maintenance_records.attested_by_id" => :records_of_others,
        "ews_alerts.assigned_to_id" => :alerts,
        "ews_alerts.resolved_by" => :alerts,
        "actuator_commands.user_id" => :device_commands,
        "provisioning_sessions.operator_id" => :flashing_sessions,
        "provisioning_sessions.supervisor_id" => :flashing_sessions
      }
    end
  end
end
