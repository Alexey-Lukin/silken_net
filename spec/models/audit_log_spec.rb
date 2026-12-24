# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe AuditLog, type: :model do
  # =========================================================================
  # ASSOCIATIONS
  # =========================================================================
  describe "associations" do
    it "belongs to user" do
      assoc = described_class.reflect_on_association(:user)
      expect(assoc.macro).to eq(:belongs_to)
    end

    it "belongs to organization" do
      assoc = described_class.reflect_on_association(:organization)
      expect(assoc.macro).to eq(:belongs_to)
    end

    it "belongs to auditable polymorphically (optional)" do
      assoc = described_class.reflect_on_association(:auditable)
      expect(assoc.macro).to eq(:belongs_to)
      expect(assoc.options[:polymorphic]).to be true
      expect(assoc.options[:optional]).to be true
    end
  end

  # =========================================================================
  # CHAIN-PAYLOAD TAMPER-EVIDENCE [ARCH.57]
  # created_at/ip_address/user_agent У хеші: підміна через update_all (повз
  # append-only колбек) мусить ламати verify_chain_integrity.
  # =========================================================================
  describe "chain-payload tamper-evidence [ARCH.57]" do
    let(:organization) { create(:organization) }
    let(:user) { create(:user, organization: organization) }

    it "verifies intact after a DB round-trip (canonical timestamp serialization)" do
      2.times do |i|
        described_class.create!(user: user, organization: organization, action: "priv_#{i}",
                                ip_address: "10.0.0.#{i}", user_agent: "console")
      end

      expect(described_class.verify_chain_integrity(organization.id))
        .to include(valid: true, verified_count: 2)
    end

    it "detects created_at tamper applied via update_all (bypasses the append-only callback)" do
      log = described_class.create!(user: user, organization: organization, action: "priv")
      described_class.where(id: log.id).update_all(created_at: 1.year.ago)

      expect(described_class.verify_chain_integrity(organization.id)[:valid]).to be false
    end

    it "detects ip_address tamper" do
      log = described_class.create!(user: user, organization: organization,
                                    action: "priv", ip_address: "10.0.0.1")
      described_class.where(id: log.id).update_all(ip_address: "203.0.113.66")

      expect(described_class.verify_chain_integrity(organization.id)[:valid]).to be false
    end

    it "maintains a separate global chain for org-less system actions (organization: nil)" do
      described_class.create!(user: user, organization: nil, action: "system_parameter_changed")

      expect(described_class.verify_chain_integrity(nil)).to include(valid: true, verified_count: 1)
      expect(described_class.verify_chain_integrity(organization.id)[:verified_count]).to eq(0)
    end

    it "keeps a pre-set created_at intact through hashing (hash-time == stored)" do
      explicit = 2.days.ago
      log = described_class.create!(user: user, organization: organization,
                                    action: "backdated", created_at: explicit)

      expect(log.created_at).to be_within(1.second).of(explicit)
      expect(described_class.verify_chain_integrity(organization.id)[:valid]).to be true
    end

    # [ARCH.66] Перелік для звірки перед печаткою. Порвати ланцюг можна двома способами: рядком, що не
    # сходиться, і хвостом, переписаним РАЗОМ із хешами, — той сам собі не суперечить.
    describe ".broken_chains" do
      def write(action, org: organization, **attrs)
        described_class.create!(user: user, organization: org, action: action, **attrs)
      end

      def broken(org, rows: [], lost_heads: 0)
        { organization_id: org&.id, rows: rows, rows_total: rows.size, lost_heads: lost_heads }
      end

      it "is empty while every chain holds, the system one included" do
        write("priv")
        write("system_row", org: nil)

        expect(described_class.broken_chains(sealed_heads: described_class.chain_heads)).to eq([])
      end

      it "names EVERY torn row, not only the first — an append-only journal never gets the first one repaired" do
        neighbour = create(:organization)
        write("priv", org: neighbour)
        first, _intact, second, _last = Array.new(4) { |i| write("priv_#{i}") }
        described_class.where(id: [ first.id, second.id ]).update_all(action: "harmless")

        expect(described_class.broken_chains).to eq([ broken(organization, rows: [ first.id, second.id ]) ])
      end

      it "calls a row without a hash torn, and the honest row after it — not" do
        write("before")
        bare = write("no_hash")
        described_class.where(id: bare.id).update_all(chain_hash: nil)
        write("after")

        expect(described_class.broken_chains).to eq([ broken(organization, rows: [ bare.id ]) ])
      end

      it "finds a tail rewritten together with its hash by the head an anchor has sealed" do
        log = write("priv")
        sealed = described_class.chain_heads
        described_class.where(id: log.id).update_all(action: "harmless")
        forged = Digest::SHA256.hexdigest("#{described_class::GENESIS_HASH}|#{log.reload.chain_payload}")
        described_class.where(id: log.id).update_all(chain_hash: forged)

        expect(described_class.verify_chain_integrity(organization.id)[:valid]).to be true
        expect(described_class.broken_chains(sealed_heads: sealed)).to eq([ broken(organization, lost_heads: 1) ])
      end

      # JSONB повертає вкладені ключі у власному порядку, тож хеш мусить не залежати від нього на жодному рівні.
      it "holds for nested metadata after a round-trip through the database" do
        write("nested", metadata: { "change" => { "to" => 2, "from" => 1, "list" => [ { "b" => 1, "a" => 2 } ] } })

        expect(described_class.broken_chains).to eq([])
      end
    end

    describe ".canonical_timestamp" do
      it "returns an empty string for blank input" do
        expect(described_class.canonical_timestamp(nil)).to eq("")
      end

      it "parses a String into the same canonical UTC form as a Time" do
        time = Time.zone.parse("2026-07-13 10:15:30.123456")

        expect(described_class.canonical_timestamp(time.iso8601(6)))
          .to eq(described_class.canonical_timestamp(time))
      end
    end
  end

  # =========================================================================
  # APPEND-ONLY [ARCH.57]
  # =========================================================================
  describe "append-only guard" do
    let(:log) { create(:audit_log) }

    it "raises on business-field mutation (would silently break the chain)" do
      expect { log.update!(action: "tampered") }
        .to raise_error(ActiveRecord::ReadOnlyRecord, /append-only/)
    end

    # ⊕ [SEC.18] Фабричний рядок несе ip/ua, тобто ЗАПЕЧАТАНИЙ (≈64+ символи), тож повторний
    # `save!` пінить відсутність колишньої 45-символьної стелі на `ip_address`: повернена,
    # вона відкидала б на валідації кожен запечатаний рядок.
    it "re-saves a sealed row (no length ceiling on ip_address)" do
      expect { log.save! }.not_to raise_error
    end

    it "raises on destroy" do
      expect { log.destroy! }.to raise_error(ActiveRecord::ReadOnlyRecord, /append-only/)
    end

    it "restricts destroying an organization that has journal rows" do
      org = log.organization
      expect(org.destroy).to be false
      expect(org.errors[:base]).to be_present
      expect(described_class.exists?(log.id)).to be true
    end
  end

  # =========================================================================
  # VALIDATIONS
  # =========================================================================
  describe "validations" do
    it "is valid with factory defaults" do
      expect(build(:audit_log)).to be_valid
    end

    it "requires action" do
      log = build(:audit_log, action: nil)
      expect(log).not_to be_valid
      expect(log.errors[:action]).to be_present
    end

    it "is valid without an auditable target (action log without a subject)" do
      expect(build(:audit_log, auditable: nil)).to be_valid
    end

    it "is valid with an auditable target" do
      expect(build(:audit_log, :with_auditable)).to be_valid
    end
  end

  # =========================================================================
  # SCOPES
  # =========================================================================
  describe "scopes" do
    describe ".recent" do
      it "orders by created_at descending" do
        old_log = create(:audit_log, created_at: 2.hours.ago)
        new_log = create(:audit_log, created_at: 1.minute.ago)

        result = described_class.recent
        expect(result.first).to eq(new_log)
        expect(result.last).to eq(old_log)
      end
    end

    describe ".by_action" do
      it "filters logs by the given action" do
        login_log  = create(:audit_log, action: "login")
        update_log = create(:audit_log, action: "update_settings")

        expect(described_class.by_action("login")).to include(login_log)
        expect(described_class.by_action("login")).not_to include(update_log)
      end

      it "returns all logs when action is blank" do
        log = create(:audit_log, action: "login")

        expect(described_class.by_action(nil)).to include(log)
        expect(described_class.by_action("")).to include(log)
      end
    end

    describe ".by_user" do
      it "filters logs by user_id" do
        user_a    = create(:user)
        user_b    = create(:user)
        log_a = create(:audit_log, user: user_a, organization: user_a.organization)
        log_b = create(:audit_log, user: user_b, organization: user_b.organization)

        expect(described_class.by_user(user_a.id)).to include(log_a)
        expect(described_class.by_user(user_a.id)).not_to include(log_b)
      end

      it "returns all logs when user_id is blank" do
        log = create(:audit_log)

        expect(described_class.by_user(nil)).to include(log)
        expect(described_class.by_user("")).to include(log)
      end
    end

    describe ".for_period" do
      it "filters logs within a time range" do
        old_log = create(:audit_log, created_at: 10.days.ago)
        recent_log = create(:audit_log, created_at: 1.day.ago)

        result = described_class.for_period(3.days.ago, Time.current)
        expect(result).to include(recent_log)
        expect(result).not_to include(old_log)
      end

      it "returns all logs when period boundaries are blank" do
        log = create(:audit_log)
        expect(described_class.for_period(nil, nil)).to include(log)
        expect(described_class.for_period("", "")).to include(log)
      end
    end
  end

  # =========================================================================
  # CRYPTO-SHREDDING ip/ua [SEC.18 форма B, ⚖️ founder 2026-11-04]
  # ip/ua печатаються ключем субʼєкта ДО хешу; ланцюг хешує шифротекст, тож
  # знищення ключа стирає дані й не ламає verify_chain_integrity.
  # =========================================================================
  describe "crypto-shredding of ip/user_agent [SEC.18]" do
    let(:organization) { create(:organization) }
    let(:user) { create(:user, organization: organization) }

    def sealed_log(**overrides)
      described_class.create!({ user: user, organization: organization, action: "acting_organization_switched",
                                ip_address: "203.0.113.42", user_agent: "curl/7.88.1" }.merge(overrides))
    end

    # `reload` несучий: читач бере ключ зі СВІЖО завантаженого субʼєкта, тож прохід
    # доводить і round-trip ключа через AR-encryption, а не памʼять інстанса.
    it "stores ciphertext on the single-row path and reads it back with the subject's key" do
      log = sealed_log.reload

      expect(log.ip_address).to be_present
      expect(log.ip_address).not_to include("203.0.113.42")
      expect(log.user_agent).not_to include("curl")
      expect(log.readable_ip_address).to eq("203.0.113.42")
      expect(log.readable_user_agent).to eq("curl/7.88.1")
    end

    it "seals on the bulk path too — insert_all skips callbacks, so the seal is explicit" do
      described_class.bulk_record!([ { user_id: user.id, organization_id: organization.id,
                                       action: "bulk_sealed", ip_address: "198.51.100.4", user_agent: "Bulk/1.0" } ])
      log = described_class.find_by!(action: "bulk_sealed")

      expect(log.ip_address).not_to include("198.51.100.4")
      expect(log.user_agent).not_to include("Bulk")
      expect(log.readable_ip_address).to eq("198.51.100.4")
      expect(log.readable_user_agent).to eq("Bulk/1.0")
      expect(described_class.verify_chain_integrity(organization.id)).to include(valid: true, verified_count: 1)
    end

    # 🔴 Регресійний пін: Rack віддає заголовки як ASCII-8BIT, а JSON-серіалізатор
    # шифратора на такому рядку з не-ASCII байтом кидає — до печатки цей самий UA
    # відкритим текстом ліг би в колонку без помилки.
    it "seals a binary-tagged non-ASCII user agent the way Rack hands headers over" do
      log = sealed_log(user_agent: "SilkenNetMobile/2.1 (Україна)".b).reload

      expect(log.readable_user_agent).to eq("SilkenNetMobile/2.1 (Україна)")
    end

    it "keeps the chain verifiable after the subject key is destroyed — and the data unreadable" do
      log = sealed_log
      sealed_log(action: "maintenance_photo_purged")
      ciphertext = log.reload.ip_address

      user.update_column(:audit_pii_key, nil)
      log.reload

      expect(described_class.verify_chain_integrity(organization.id)).to include(valid: true, verified_count: 2)
      expect(log.ip_address).to eq(ciphertext), "стирання не переписує рядок"
      expect(log.readable_ip_address).to be_nil
      expect(log.readable_user_agent).to be_nil
    end

    it "does not resurrect erased rows when the subject later gets a fresh key" do
      erased = sealed_log
      user.update_column(:audit_pii_key, nil)
      sealed_log(action: "maintenance_photo_purged")

      expect(user.reload.audit_pii_key).to be_present # ліхтар: новий ключ справді народився
      expect(erased.reload.readable_ip_address).to be_nil
    end

    it "mints no key for a row without ip/ua (data minimisation) and reads such a row as nil" do
      log = described_class.create!(user: user, organization: organization, action: "system_parameter_changed")

      expect(user.reload.audit_pii_key).to be_nil
      expect(log.readable_ip_address).to be_nil
    end
  end

  # =========================================================================
  # METADATA (changeset)
  # =========================================================================
  describe "metadata" do
    it "stores changeset data as JSONB" do
      log = create(:audit_log, metadata: { old: "idle", new: "active" })
      log.reload

      expect(log.metadata).to eq("old" => "idle", "new" => "active")
    end
  end

  # =========================================================================
  # HOT-PATH: ASYNC & BULK WRITING
  # =========================================================================
  describe ".record_async!" do
    it "enqueues an AuditLogWorker job" do
      user = create(:user)
      attrs = {
        user_id: user.id,
        organization_id: user.organization_id,
        action: "login",
        ip_address: "10.0.0.1"
      }

      expect { described_class.record_async!(attrs) }
        .to change(AuditLogWorker.jobs, :size).by(1)
      # [DOC-T.131 · W5] Новий джоб несе рівно один аргумент — колишнього прапора архіву
      # немає; його арність у воркері лишається лише для джобів, поставлених до деплою.
      expect(AuditLogWorker.jobs.last["args"].size).to eq(1)
    end
  end

  describe ".bulk_record!" do
    it "creates multiple records with a single INSERT" do
      user = create(:user)
      entries = 3.times.map do |i|
        {
          user_id: user.id,
          organization_id: user.organization_id,
          action: "bulk_action_#{i}"
        }
      end

      expect { described_class.bulk_record!(entries) }
        .to change(described_class, :count).by(3)
    end

    it "does nothing when entries are blank" do
      expect { described_class.bulk_record!([]) }.not_to change(described_class, :count)
      expect { described_class.bulk_record!(nil) }.not_to change(described_class, :count)
    end

    it "computes chain_hash for each entry in bulk" do
      user = create(:user)
      entries = 3.times.map do |i|
        {
          user_id: user.id,
          organization_id: user.organization_id,
          action: "bulk_action_#{i}"
        }
      end

      described_class.bulk_record!(entries)

      logs = described_class.where(action: "bulk_action_0".."bulk_action_2").order(:id)
      expect(logs.all? { |l| l.chain_hash.present? }).to be true
      expect(logs.map(&:chain_hash).uniq.size).to eq(3) # all hashes are unique
    end
  end

  # =========================================================================
  # CHAIN HASH (Immutable Integrity)
  # =========================================================================
  describe "chain_hash" do
    it "computes chain_hash on create" do
      log = create(:audit_log)
      expect(log.chain_hash).to be_present
      expect(log.chain_hash.length).to eq(64) # SHA-256 hex
    end

    it "chains hashes sequentially per organization" do
      user = create(:user)
      log1 = create(:audit_log, user: user, organization: user.organization, action: "first")
      log2 = create(:audit_log, user: user, organization: user.organization, action: "second")

      expect(log1.chain_hash).not_to eq(log2.chain_hash)

      # Verify that log2's hash depends on log1's hash
      expected_payload = log2.chain_payload
      expected_hash = Digest::SHA256.hexdigest("#{log1.chain_hash}|#{expected_payload}")
      expect(log2.chain_hash).to eq(expected_hash)
    end

    it "uses GENESIS as previous hash for first record in organization" do
      log = create(:audit_log)
      expected = Digest::SHA256.hexdigest("#{AuditLog::GENESIS_HASH}|#{log.chain_payload}")
      expect(log.chain_hash).to eq(expected)
    end

    it "maintains separate chains per organization" do
      user_a = create(:user)
      user_b = create(:user)

      log_a = create(:audit_log, user: user_a, organization: user_a.organization)
      log_b = create(:audit_log, user: user_b, organization: user_b.organization)

      # Both are first in their org → both use GENESIS
      expected_a = Digest::SHA256.hexdigest("#{AuditLog::GENESIS_HASH}|#{log_a.chain_payload}")
      expected_b = Digest::SHA256.hexdigest("#{AuditLog::GENESIS_HASH}|#{log_b.chain_payload}")

      expect(log_a.chain_hash).to eq(expected_a)
      expect(log_b.chain_hash).to eq(expected_b)
    end
  end

  # =========================================================================
  # CHAIN INTEGRITY VERIFICATION
  # =========================================================================
  describe ".verify_chain_integrity" do
    it "returns valid for a correct chain" do
      user = create(:user)
      3.times { |i| create(:audit_log, user: user, organization: user.organization, action: "action_#{i}") }

      result = described_class.verify_chain_integrity(user.organization_id)
      expect(result[:valid]).to be true
      expect(result[:verified_count]).to eq(3)
    end

    it "detects tampering (modified record)" do
      user = create(:user)
      log1 = create(:audit_log, user: user, organization: user.organization, action: "original")
      create(:audit_log, user: user, organization: user.organization, action: "second")

      # Tamper with first record
      log1.update_column(:chain_hash, "tampered_hash_value")

      result = described_class.verify_chain_integrity(user.organization_id)
      expect(result[:valid]).to be false
      expect(result[:broken_at]).to eq(log1.id)
    end

    it "returns valid with zero records" do
      result = described_class.verify_chain_integrity(999_999)
      expect(result[:valid]).to be true
      expect(result[:verified_count]).to eq(0)
    end
  end

  # =========================================================================
  # CHAIN_PAYLOAD DETERMINISM
  # =========================================================================
  describe "#chain_payload" do
    it "produces deterministic payload from business fields" do
      user = create(:user)
      log = create(:audit_log, user: user, organization: user.organization,
                   action: "test_action", metadata: { "b" => 2, "a" => 1 })

      payload1 = log.chain_payload
      payload2 = log.chain_payload
      expect(payload1).to eq(payload2)
    end

    it "sorts metadata keys for deterministic hashing" do
      user = create(:user)
      log = create(:audit_log, user: user, organization: user.organization,
                   metadata: { "z_key" => "last", "a_key" => "first" })

      payload = log.chain_payload
      # Sorted order: a_key before z_key
      expect(payload).to include('"a_key":"first"')
    end

    it "handles nil metadata gracefully" do
      user = create(:user)
      log = create(:audit_log, user: user, organization: user.organization, metadata: nil)

      expect { log.chain_payload }.not_to raise_error
    end

    it "handles empty hash metadata" do
      user = create(:user)
      log = create(:audit_log, user: user, organization: user.organization, metadata: {})

      expect { log.chain_payload }.not_to raise_error
    end
  end

  # =========================================================================
  # TAMPER DETECTION (MODIFIED CHAIN_HASH)
  # =========================================================================
  describe ".verify_chain_integrity — advanced tampering" do
    it "detects tampering when metadata is modified after creation" do
      user = create(:user)
      log = create(:audit_log, user: user, organization: user.organization,
                   action: "system_parameter_changed", metadata: { "status" => "active" })

      # Verify chain is valid before tampering
      result = described_class.verify_chain_integrity(user.organization_id)
      expect(result[:valid]).to be true

      # Tamper with metadata (bypass callbacks)
      log.update_column(:metadata, { "status" => "hacked" }.to_json)

      result = described_class.verify_chain_integrity(user.organization_id)
      expect(result[:valid]).to be false
      expect(result[:broken_at]).to eq(log.id)
    end

    it "detects chain break when middle record is deleted" do
      user = create(:user)
      log1 = create(:audit_log, user: user, organization: user.organization, action: "first")
      log2 = create(:audit_log, user: user, organization: user.organization, action: "second")
      _log3 = create(:audit_log, user: user, organization: user.organization, action: "third")

      # Delete middle record (breaks chain)
      log2.delete

      result = described_class.verify_chain_integrity(user.organization_id)
      # Chain should break at log3, because its previous_hash references log2 which is gone
      expect(result[:valid]).to be false
    end
  end

  # =========================================================================
  # BULK_RECORD! ADVISORY LOCK
  # =========================================================================
  describe ".bulk_record! chain ordering" do
    it "chains hashes correctly across multiple bulk entries" do
      user = create(:user)

      # First: single record
      create(:audit_log, user: user, organization: user.organization, action: "pre_bulk")

      # Then: bulk insert
      entries = 3.times.map do |i|
        {
          user_id: user.id,
          organization_id: user.organization_id,
          action: "bulk_#{i}",
          ip_address: "127.0.0.1"
        }
      end
      described_class.bulk_record!(entries)

      # Verify entire chain is intact
      result = described_class.verify_chain_integrity(user.organization_id)
      expect(result[:valid]).to be true
      expect(result[:verified_count]).to eq(4) # 1 pre_bulk + 3 bulk
    end
  end

  describe "compute_chain_hash Prosopite integration" do
    it "calls Prosopite.pause and resume when Prosopite is defined" do
      # Prosopite is defined in test env via rails_helper
      user = create(:user)

      if defined?(Prosopite)
        allow(Prosopite).to receive(:pause)
        allow(Prosopite).to receive(:resume)
      end

      log = create(:audit_log, user: user, organization: user.organization)
      expect(log.chain_hash).to be_present

      if defined?(Prosopite)
        expect(Prosopite).to have_received(:pause).at_least(:once)
        expect(Prosopite).to have_received(:resume).at_least(:once)
      end
    end

    it "computes the chain hash without Prosopite (production path)" do
      # У production гема Prosopite немає (група :development,:test) —
      # defined?-guard мусить тримати шлях без NameError.
      hide_const("Prosopite")
      user = create(:user)

      log = create(:audit_log, user: user, organization: user.organization)

      expect(log.chain_hash).to be_present
    end
  end
end
