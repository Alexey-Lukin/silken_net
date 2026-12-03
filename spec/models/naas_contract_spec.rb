# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe NaasContract, type: :model do
  before do
    silence_broadcasts!(:tree_map)
  end

  describe "#terminate_early!" do
    let(:organization) { create(:organization) }
    let(:cluster) { create(:cluster, organization: organization) }
    let(:contract) { create(:naas_contract, organization: organization, cluster: cluster, status: :active) }

    it "changes status to cancelled and sets cancelled_at" do
      contract.terminate_early!
      contract.reload

      expect(contract).to be_status_cancelled
      expect(contract.cancelled_at).to be_present
    end

    it "raises when contract is not active" do
      contract.update_column(:status, described_class.statuses[:draft])

      expect { contract.terminate_early! }.to raise_error(RuntimeError, /не активний/)
    end

    it "raises when minimum days before exit not met" do
      contract.update!(start_date: 10.days.ago, min_days_before_exit: 60)

      expect { contract.terminate_early! }.to raise_error(RuntimeError, /Мінімальний термін/)
    end

    # [BIZ.22, ⚖️ 2026-08-30] Опція 1 MSA: refund/fee у результаті НЕ існують, а форфейтуру
    # знято зрізом W2 (⚖️ founder 2026-12-03, Q1) — розірвання повертає лише `true` і нічого
    # не ставить у чергу. Негативний пін стереже, щоб redemption-механіка чи спалення не
    # повернулись у контракт сервісу тихо (offering_lexicon_check перейменовану форму не ловить).
    it "returns true and enqueues nothing — no refund, fee or forfeiture under MSA Option 1" do
      contract.update!(early_exit_fee_percent: 10)

      expect(contract.terminate_early!).to be(true)
      # Єдина джоба — аудит-слід переходу в `:cancelled` [ARCH.57].
      expect(Sidekiq::Worker.jobs.map { |j| j["class"] } - %w[AuditLogWorker]).to be_empty
    end
  end

  describe "cancellation_terms store_accessor" do
    let(:organization) { create(:organization) }
    let(:cluster) { create(:cluster, organization: organization) }
    let(:contract) { create(:naas_contract, organization: organization, cluster: cluster) }

    it "reads and writes early_exit_fee_percent" do
      contract.update!(early_exit_fee_percent: 15)

      expect(contract.reload.early_exit_fee_percent).to eq(15)
    end

    it "reads and writes min_days_before_exit" do
      contract.update!(min_days_before_exit: 30)

      expect(contract.reload.min_days_before_exit).to eq(30)
    end
  end

  # [UI.10] Пʼять прикладів `#current_yield_performance` знято разом із методом
  # (присуд власника 2026-08-14). 🔴 Варте перенесення: жоден із них не міг
  # спіймати дефект, бо всі пінили АРИФМЕТИКУ (`2500/10000 → 25`) — вона була
  # бездоганна. Хибними були ОДИНИЦІ операндів (SCC ÷ USD) і підпис колонки, а
  # питання «що це число означає» не ставив жоден приклад. Приклад на `.clamp`
  # навіть цементував маскування: він доводив, що 200% стають 100%, тобто
  # стверджував як контракт саме те, що ховало безглуздя.
  describe "#current_yield_performance" do
    it "більше не існує — величина не мала одиниці, а датчик мав чужий підпис" do
      expect(described_class.new).not_to respond_to(:current_yield_performance)
    end
  end

  describe "scopes" do
    let(:organization) { create(:organization) }
    let(:cluster) { create(:cluster, organization: organization) }

    describe ".active" do
      it "returns only active contracts" do
        active = create(:naas_contract, organization: organization, cluster: cluster, status: :active)
        draft = create(:naas_contract, organization: organization, cluster: cluster, status: :draft)

        expect(described_class.active).to include(active)
        expect(described_class.active).not_to include(draft)
      end
    end

    describe ".pending_completion" do
      it "returns active contracts past their end date" do
        expired = create(:naas_contract, organization: organization, cluster: cluster,
          status: :active, end_date: 1.day.ago)
        ongoing = create(:naas_contract, organization: organization, cluster: cluster,
          status: :active, end_date: 1.month.from_now)

        expect(described_class.pending_completion).to include(expired)
        expect(described_class.pending_completion).not_to include(ongoing)
      end
    end
  end

  describe "validations" do
    let(:organization) { create(:organization) }
    let(:cluster) { create(:cluster, organization: organization) }

    it "requires total_service_fee to be positive" do
      contract = build(:naas_contract, organization: organization, cluster: cluster, total_service_fee: -1)
      expect(contract).not_to be_valid
    end

    it "requires start_date" do
      contract = build(:naas_contract, organization: organization, cluster: cluster, start_date: nil)
      expect(contract).not_to be_valid
    end

    it "requires end_date" do
      contract = build(:naas_contract, organization: organization, cluster: cluster, end_date: nil)
      expect(contract).not_to be_valid
    end

    it "requires end_date after start_date" do
      contract = build(:naas_contract, organization: organization, cluster: cluster,
        start_date: 1.month.from_now, end_date: 1.month.ago)
      expect(contract).not_to be_valid
      expect(contract.errors[:end_date]).to be_present
    end
  end

  # =========================================================================
  # AASM STATE MACHINE
  # =========================================================================
  describe "AASM state machine" do
    let(:organization) { create(:organization) }
    let(:cluster) { create(:cluster, organization: organization) }

    describe "initial state" do
      it "starts as draft" do
        contract = build(:naas_contract, organization: organization, cluster: cluster, status: :draft)
        expect(contract).to be_draft
      end
    end

    describe "#activate!" do
      it "transitions from draft to active" do
        contract = create(:naas_contract, organization: organization, cluster: cluster, status: :draft)
        contract.activate!
        expect(contract.reload).to be_status_active
      end

      it "rejects transition from fulfilled" do
        contract = create(:naas_contract, organization: organization, cluster: cluster, status: :fulfilled)
        expect { contract.activate! }.to raise_error(AASM::InvalidTransition)
      end
    end

    describe "#fulfill!" do
      it "transitions from active to fulfilled" do
        contract = create(:naas_contract, organization: organization, cluster: cluster, status: :active)
        contract.fulfill!
        expect(contract.reload).to be_status_fulfilled
      end
    end

    describe "#cancel!" do
      it "transitions from draft to cancelled" do
        contract = create(:naas_contract, organization: organization, cluster: cluster, status: :draft)
        contract.cancel!
        expect(contract.reload).to be_status_cancelled
      end

      it "transitions from active to cancelled" do
        contract = create(:naas_contract, organization: organization, cluster: cluster, status: :active)
        contract.cancel!
        expect(contract.reload).to be_status_cancelled
      end
    end

    describe "may_ query methods" do
      it "reports valid transitions from draft" do
        contract = build(:naas_contract, organization: organization, cluster: cluster, status: :draft)
        expect(contract.may_activate?).to be true
        expect(contract.may_fulfill?).to be false
        expect(contract.may_cancel?).to be true
      end
    end
  end

  # [ARCH.57] Кожна зміна статусу контракту → audit-ланцюг організації.
  # Хук = saved_change_to_status? — МУСИТЬ ловити і raw update!-шлях (cancel у
  # ContractTerminationService іде повз AASM).
  describe "contract audit-trail [ARCH.57]" do
    let!(:oracle) do
      create(:user, :super_admin, email_address: "oracle.executioner@system.silkennet.com",
                                  first_name: "Oracle", last_name: "Executioner")
    end
    let(:contract) { create(:naas_contract, status: :draft) }

    it "records an AASM transition into the org chain" do
      expect { contract.activate! }.to change { AuditLogWorker.jobs.size }.by(1)

      job = AuditLogWorker.jobs.last
      attrs = job["args"].first
      expect(attrs["action"]).to eq("naas_contract_to_active")
      expect(attrs["organization_id"]).to eq(contract.organization_id)
      expect(attrs["metadata"]).to include("from" => "draft", "to" => "active")
    end

    it "records a raw update!(status:) that bypasses AASM (the production cancel path)" do
      contract.update!(status: :active)
      AuditLogWorker.jobs.clear

      expect { contract.update!(status: :cancelled) }
        .to change { AuditLogWorker.jobs.size }.by(1)

      attrs = AuditLogWorker.jobs.last["args"].first
      expect(attrs["action"]).to eq("naas_contract_to_cancelled")
      expect(attrs["metadata"]).to include("from" => "active", "to" => "cancelled")
    end

    it "does not record non-status updates" do
      expect { contract.update!(total_service_fee: contract.total_service_fee + 1) }
        .not_to change { AuditLogWorker.jobs.size }
    end
  end
end
