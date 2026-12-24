# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [ARCH.57] Контракт концерну: актор-резолюція (людський → системний → WARN-skip),
# auditable-обробка (AR-сутність або nil для безсуб'єктних дій).
RSpec.describe Auditable do
  let(:host) do
    Class.new do
      include Auditable
    end.new
  end

  let!(:oracle) do
    create(:user, :super_admin, email_address: "oracle.executioner@system.silkennet.com",
                                first_name: "Oracle", last_name: "Executioner")
  end

  describe "#record_audit_trail!" do
    it "uses the explicit human initiator when given" do
      human = create(:user)

      host.record_audit_trail!(action: "probe", organization_id: nil,
                               auditable: nil, user_id: human.id)

      attrs = AuditLogWorker.jobs.last["args"].first
      expect(attrs["user_id"]).to eq(human.id)
      expect(attrs["auditable_type"]).to be_nil
    end

    it "falls back to the system actor (oracle_executioner)" do
      host.record_audit_trail!(action: "probe", organization_id: nil, auditable: nil)

      expect(AuditLogWorker.jobs.last["args"].first["user_id"]).to eq(oracle.id)
    end

    it "records the auditable entity when given" do
      org = create(:organization)

      host.record_audit_trail!(action: "probe", organization_id: org.id, auditable: org)

      attrs = AuditLogWorker.jobs.last["args"].first
      expect(attrs["auditable_type"]).to eq("Organization")
      expect(attrs["auditable_id"]).to eq(org.id)
    end

    # Черга `low` остання в строгому порядку, тож рядок лягає в журнал коли завгодно після дії — а хеш
    # запечатує мітку назавжди.
    it "stamps the row with the moment of the action, not of the queue drain" do
      org = create(:organization)
      human = create(:user, organization: org)
      acted_at = Time.utc(2026, 12, 24, 10, 0, 0, 123_456)

      travel_to(acted_at, with_usec: true) do
        host.record_audit_trail!(action: "probe", organization_id: org.id, auditable: nil, user_id: human.id)
      end
      travel_to(acted_at + 2.days) { AuditLogWorker.drain }

      expect(AuditLog.where(action: "probe").sole.created_at).to eq(acted_at)
      expect(AuditLog.verify_chain_integrity(org.id)).to eq(valid: true, verified_count: 1)
    end

    it "skips with a WARN when no actor is resolvable (chain requires a user)" do
      oracle.sessions.destroy_all
      oracle.destroy!
      allow(Rails.logger).to receive(:warn)

      expect { host.record_audit_trail!(action: "probe", organization_id: nil, auditable: nil) }
        .not_to change { AuditLogWorker.jobs.size }

      expect(Rails.logger).to have_received(:warn).with(/AuditLog skip probe/)
    end
  end

  # [SEC.25 Ф2] Дія з перемкнутого контексту (super_admin працює в чужій організації)
  # мусить нести це в сліді — інакше організація бачить наслідок без запису про те,
  # що виконавець прийшов ззовні.
  describe "мітка перемкнутого контексту" do
    let(:human) { create(:user) }

    after { Current.reset }

    it "додає acting-контекст, коли організації різні" do
      Current.acting_organization_id = 42
      Current.home_organization_id = 7

      host.record_audit_trail!(action: "probe", organization_id: 42, auditable: nil, user_id: human.id)

      metadata = AuditLogWorker.jobs.last["args"].first["metadata"]
      expect(metadata["acting_organization_id"]).to eq(42)
      # [SEC.36 ⚖️ 2026-11-04] Мітка — так; id ЧУЖОГО тенанта (домашньої організації
      # співробітника) у незмінному ланцюгу цільової — ні: її адмін читає блоб на показі.
      expect(metadata.keys).to eq([ "acting_organization_id" ])
    end

    it "НЕ додає мітки, коли людина працює у власній організації" do
      Current.acting_organization_id = 7
      Current.home_organization_id = 7

      host.record_audit_trail!(action: "probe", organization_id: 7, auditable: nil, user_id: human.id)

      expect(AuditLogWorker.jobs.last["args"].first["metadata"]).to be_empty
    end

    # Синхронний рядок цього хука не проходить, тож мітку ставить сам — і вона мусить лягти ДО хешу.
    it "несе мітку й на рядку, записаному синхронно" do
      org = create(:organization)
      Current.acting_organization_id = org.id
      Current.home_organization_id = org.id + 1

      log = AuditLog.create!(action: "probe", organization: org, user: human, metadata: { note: "x" })

      expect(log.reload.metadata).to eq("note" => "x", "acting_organization_id" => org.id)
      expect(AuditLog.verify_chain_integrity(org.id)[:valid]).to be(true)
    end

    # Sidekiq `Current` не виставляє: відсутність мітки має читатись як «системна
    # дія», а не як загублений слід.
    it "НЕ додає мітки на системному шляху, де контексту немає взагалі" do
      host.record_audit_trail!(action: "probe", organization_id: nil, auditable: nil, user_id: human.id)

      expect(AuditLogWorker.jobs.last["args"].first["metadata"]).to be_empty
    end
  end
end
