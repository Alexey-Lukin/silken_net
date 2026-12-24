# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Audit log chain integrity and reporting" do
  let(:organization) { create(:organization) }
  let(:user) { create(:user, :admin, organization: organization) }

  # ---------------------------------------------------------------------------
  # AuditLog model — chain hash integrity
  # ---------------------------------------------------------------------------
  describe "AuditLog chain integrity" do
    it "computes chain hash on create forming a hash chain" do
      log1 = AuditLog.create!(
        user: user,
        organization: organization,
        action: "login",
        metadata: { ip: "1.2.3.4" }
      )
      expect(log1.chain_hash).to be_present

      log2 = AuditLog.create!(
        user: user,
        organization: organization,
        action: "system_parameter_changed",
        metadata: { field: "name" }
      )
      expect(log2.chain_hash).to be_present
      expect(log2.chain_hash).not_to eq(log1.chain_hash)
    end

    it "verifies chain integrity successfully" do
      3.times do |i|
        AuditLog.create!(
          user: user,
          organization: organization,
          action: "action_#{i}",
          metadata: { step: i }
        )
      end

      result = AuditLog.verify_chain_integrity(organization.id)
      expect(result[:valid]).to be true
      expect(result[:verified_count]).to eq(3)
    end

    it "detects tampered chain" do
      log1 = AuditLog.create!(user: user, organization: organization, action: "first")
      AuditLog.create!(user: user, organization: organization, action: "second")

      # Tamper with first record
      log1.update_column(:chain_hash, "tampered_hash")

      result = AuditLog.verify_chain_integrity(organization.id)
      expect(result[:valid]).to be false
      expect(result[:broken_at]).to be_present
    end

    it "records async via Sidekiq" do
      allow(AuditLogWorker).to receive(:perform_async)

      AuditLog.record_async!(
        {
          user_id: user.id,
          organization_id: organization.id,
          action: "async_test"
        }
      )

      expect(AuditLogWorker).to have_received(:perform_async)
    end

    it "bulk records with chain hashes" do
      entries = 3.times.map do |i|
        {
          user_id: user.id,
          organization_id: organization.id,
          action: "bulk_#{i}",
          metadata: { index: i }
        }
      end

      expect {
        AuditLog.bulk_record!(entries)
      }.to change(AuditLog, :count).by(3)

      logs = AuditLog.where(organization: organization).order(:id)
      logs.each { |log| expect(log.chain_hash).to be_present }

      result = AuditLog.verify_chain_integrity(organization.id)
      expect(result[:valid]).to be true
    end

    it "handles empty bulk record gracefully" do
      expect { AuditLog.bulk_record!([]) }.not_to change(AuditLog, :count)
    end

    it "maintains separate chains per organization" do
      org2 = create(:organization)
      user2 = create(:user, :admin, organization: org2)

      AuditLog.create!(user: user, organization: organization, action: "org1_action")
      AuditLog.create!(user: user2, organization: org2, action: "org2_action")

      result1 = AuditLog.verify_chain_integrity(organization.id)
      result2 = AuditLog.verify_chain_integrity(org2.id)

      expect(result1[:valid]).to be true
      expect(result2[:valid]).to be true
    end
  end

  # ---------------------------------------------------------------------------
  # Два писачі одного ланцюга водночас. INSERT рядка журналу просить рядки організації й людини по зовнішніх ключах,
  # тож хто змінив їх ДО замка ланцюга, стоїть навхрест із тим, хто пише вже під замком: Postgres обриває одного з двох.
  # Зʼєднання справжні: транзакційні фікстури ділять одне на всі потоки, і приклад був би зелений за будь-якого порядку.
  # ---------------------------------------------------------------------------
  describe "two writers of one chain at the same moment" do
    self.use_transactional_tests = false

    after { [ AuditLog, User, Organization ].each(&:delete_all) } # гард `rails_helper` вимагає порожньої бази

    # Блок — другий писач. Перший тримає замок ланцюга, доки другий не стане по нього в чергу, і лише тоді пише.
    def write_first(**attrs)
      second = nil
      AuditLog.transaction do
        AuditLog.connection.execute("SELECT pg_advisory_xact_lock(#{AuditLog::CHAIN_LOCK_NS}, #{organization.id})")
        second = Thread.new { yield }
        Prosopite.pause { Timeout.timeout(15) { sleep 0.01 until second_in_line? } }
        AuditLog.create!(user: user, organization: organization, action: "first", **attrs)
      end
    ensure
      second&.join
    end

    def second_in_line?
      AuditLog.connection.select_value(<<~SQL)
        SELECT EXISTS (SELECT 1 FROM pg_locks JOIN pg_database ON pg_database.oid = database
                       WHERE datname = current_database() AND locktype = 'advisory' AND NOT granted
                         AND classid = #{AuditLog::CHAIN_LOCK_NS} AND objid = #{organization.id})
      SQL
    end

    it "makes an organization being renamed wait its turn" do
      headers = { "Authorization" => "Bearer #{user.generate_token_for(:api_access)}" }

      write_first { patch "/settings", headers: headers, params: { organization: { name: "Нова назва" } }, as: :json }

      expect(response).to have_http_status(:ok)
      expect(AuditLog.order(:id).pluck(:action)).to eq(%w[first organization_settings_changed])
    end

    it "makes the first sealed row of a person wait its turn" do
      from = { ip_address: "203.0.113.7", user_agent: "curl/8" }
      person = User.find(user.id) # ключ печатки народжується в рядку людини

      write_first(**from) { AuditLog.create!(user: person, organization: organization, action: "second", **from) }

      expect(AuditLog.includes(:user).order(:id).map { |log| [ log.action, log.readable_ip_address ] })
        .to eq([ [ "first", "203.0.113.7" ], [ "second", "203.0.113.7" ] ])
    end
  end

  # ---------------------------------------------------------------------------
  # AuditLog scopes
  # ---------------------------------------------------------------------------
  describe "AuditLog scopes" do
    before do
      create(:audit_log, user: user, organization: organization, action: "login",
             ip_address: "192.168.1.1", created_at: 2.days.ago)
      create(:audit_log, user: user, organization: organization, action: "system_parameter_changed",
             ip_address: "10.0.0.1", created_at: 1.day.ago)
    end

    it "filters by action" do
      expect(AuditLog.by_action("login").count).to eq(1)
    end

    it "filters by user" do
      expect(AuditLog.by_user(user.id).count).to eq(2)
    end

    it "filters by period" do
      expect(AuditLog.for_period(3.days.ago, Time.current).count).to eq(2)
      expect(AuditLog.for_period(1.5.days.ago, Time.current).count).to eq(1)
    end
  end
end
