# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe ContractTerminationService do
  before do
    silence_broadcasts!(:tree_map)
  end

  let(:organization) { create(:organization) }
  let(:cluster) { create(:cluster, organization: organization) }
  let(:contract) { create(:naas_contract, organization: organization, cluster: cluster, status: :active) }

  describe ".call" do
    it "changes status to cancelled and sets cancelled_at" do
      described_class.call(contract)
      contract.reload

      expect(contract).to be_status_cancelled
      expect(contract.cancelled_at).to be_present
    end

    it "raises when contract is not active" do
      contract.update_column(:status, NaasContract.statuses[:draft])

      expect { described_class.call(contract) }.to raise_error(RuntimeError, /не активний/)
    end

    it "raises when minimum days before exit not met" do
      contract.update!(start_date: 10.days.ago, min_days_before_exit: 60)

      expect { described_class.call(contract) }.to raise_error(RuntimeError, /Мінімальний термін/)
    end

    # [BIZ.22, ⚖️ 2026-08-30] Опція 1 MSA: refund/fee у результаті не існують, а форфейтуру
    # знято зрізом W2 (⚖️ founder 2026-12-03, Q1) — точна рівність `true` і порожня черга
    # (крім аудит-сліду) є негативним піном проти тихого повернення обох.
    it "returns true and enqueues nothing but the audit trail — no refund, fee or forfeiture" do
      contract.update!(early_exit_fee_percent: 10)

      expect(described_class.call(contract)).to be(true)
      expect(Sidekiq::Worker.jobs.map { |j| j["class"] } - %w[AuditLogWorker]).to be_empty
    end

    context "when the transaction rolls back" do
      it "leaves the contract active" do
        original_update = contract.method(:update!)
        allow(contract).to receive(:update!) do |**args|
          original_update.call(**args)
          raise StandardError, "DB constraint violation"
        end

        expect { described_class.call(contract) }.to raise_error(StandardError, "DB constraint violation")

        expect(contract.reload).to be_status_active
      end
    end
  end
end
