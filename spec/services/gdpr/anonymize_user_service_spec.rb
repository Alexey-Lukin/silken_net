# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Gdpr::AnonymizeUserService do
  let(:organization) { create(:organization) }
  let!(:user) do
    create(:user, :forester,
           organization: organization,
           first_name: "Тарас", last_name: "Мельник",
           password: "Sup3r!Passw0rd12", password_confirmation: "Sup3r!Passw0rd12")
  end

  describe "#perform" do
    it "scrubs every PII field of the user row to a tombstone" do
      described_class.call(user)
      user.reload

      expect(user.email_address).to eq("erased-#{user.id}@anonymized.invalid")
      expect(user.first_name).to be_nil
      expect(user.last_name).to be_nil
      expect(user.push_token).to be_nil
      expect(user.organization_id).to be_nil
    end

    it "destroys sessions together with their encrypted secrets" do
      user.sessions.create!(ip_address: "203.0.113.7", user_agent: "FieldTablet/1.0")

      expect { described_class.call(user) }
        .to change { user.sessions.count }.from(1).to(0)
    end

    # Консоль: на входи вже дивились, і людина увійшла знову. Субʼєкт без організації, тож хук її зміни тут мовчить.
    it "destroys the sessions opened since this very object last looked" do
      subject = create(:user, :super_admin, organization: nil).tap { |person| person.sessions.load }
      create(:session, user: User.find(subject.id))

      described_class.call(subject)

      expect(Session.where(user_id: subject.id)).to be_empty
    end

    # Стертого виконавця екран пише «Невідомий», а колезі тривога відповідає «вже взяв інший». Другий субʼєкт організації не
    # мав, тож зміна організації про нього мовчить.
    it "returns the active alerts the subject has taken to nobody" do
      subjects = [ user, create(:user, :super_admin, organization: nil) ]
      alerts = subjects.map { |subject| create(:ews_alert, assignee: subject, assigned_at: 1.hour.ago) }

      subjects.each { |subject| described_class.call(subject) }

      expect(alerts.map(&:reload)).to all(have_attributes(assigned_to_id: nil, assigned_at: nil))
    end

    # Анонімізація і Є ефективним offboarding-ом: вхід далі неможливий за
    # побудовою, окремого механізму деактивації не потрібно (SEC.16 🔗).
    it "makes login impossible afterwards" do
      described_class.call(user)
      user.reload

      expect(user.password_digest).to be_nil
      expect(user.authenticate("Sup3r!Passw0rd12")).to be(false)
      expect(user.mfa_enabled?).to be(false)
    end

    it "persists an audit trail BEFORE the mutation, with zero PII in metadata" do
      user.sessions.create!(ip_address: "203.0.113.7", user_agent: "FieldTablet/1.0")

      expect { described_class.call(user) }.to change(AuditLog, :count).by(1)

      trail = AuditLog.order(:id).last
      expect(trail.action).to eq("user_anonymized")
      expect(trail.auditable_id).to eq(user.id)
      expect(trail.metadata["sessions_destroyed"]).to eq(1)
      expect(JSON.generate(trail.metadata)).not_to include("Тарас", "203.0.113.7")
    end

    # 🔴 КЛЮЧОВИЙ пін: append-only ланцюг журналу ПЕРЕЖИВАЄ анонімізацію неушкодженим,
    # хоч ip/user_agent тепер СТЕРТО [SEC.18 форма B] — ланцюг хешує шифротекст, а
    # стирає знищення ключа, не переписування рядка. Пара з прикладом нижче.
    it "leaves the audit chain integrity intact" do
      AuditLog.create!(
        user_id: user.id, organization_id: organization.id,
        action: "acting_organization_switched",
        auditable_type: "Organization", auditable_id: organization.id,
        ip_address: "198.51.100.4", user_agent: "Chrome", metadata: {}
      )

      described_class.call(user)

      expect(AuditLog.verify_chain_integrity(organization.id)).to include(valid: true)
    end

    # [SEC.18 форма B] Стирання = знищення ключа. ⚠️ Фікстура свідомо через `user_id:`:
    # тоді ключ народжує ВЛАСНИЙ інстанс субʼєкта всередині `AuditLog`, а `user`, який
    # іде в сервіс, тримає `nil` у памʼяті — рівно та форма, на якій `update!(key: nil)`
    # dirty-трекінг мовчки викидав би з UPDATE (звідси `shred_audit_pii_key!`).
    it "erases the subject's audit ip/user_agent by destroying the key, leaving the row untouched" do
      log = AuditLog.create!(
        user_id: user.id, organization_id: organization.id,
        action: "acting_organization_switched",
        auditable_type: "Organization", auditable_id: organization.id,
        ip_address: "198.51.100.4", user_agent: "Chrome", metadata: {}
      )
      expect(log.readable_ip_address).to eq("198.51.100.4") # ліхтар: до стирання читається
      ciphertext = log.reload.ip_address

      described_class.call(user)
      log.reload

      expect(user.reload.audit_pii_key).to be_nil
      expect(log.ip_address).to eq(ciphertext), "стирання не переписує рядок"
      expect(log.readable_ip_address).to be_nil
      expect(log.readable_user_agent).to be_nil
    end

    it "does not touch evidence-backed maintenance records" do
      cluster = create(:cluster, organization: organization)
      tree = create(:tree, cluster: cluster)
      record = create(:maintenance_record, maintainable: tree, user: user,
                                           action_type: :inspection, performed_at: 1.day.ago,
                                           notes: "Інспекція перед анонімізацією автора.")

      described_class.call(user)

      expect(record.reload.notes).to include("Інспекція")
      expect(record.user_id).to eq(user.id)
    end

    it "rolls back atomically when the user row cannot be scrubbed" do
      user.sessions.create!(ip_address: "203.0.113.7", user_agent: "FieldTablet/1.0")
      allow(user).to receive(:update!).and_raise(ActiveRecord::RecordInvalid)

      begin
        described_class.call(user)
      rescue ActiveRecord::RecordInvalid
        nil
      end

      expect(user.sessions.count).to eq(1)
      expect(AuditLog.where(action: "user_anonymized")).to be_empty
    end
  end
end
