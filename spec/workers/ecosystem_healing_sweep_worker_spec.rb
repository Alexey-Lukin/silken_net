# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# Сторож загубленого зцілення: запис, чий воркер не поставлено (мітка лишилась), дістає постановку тим
# самим методом, що й колбек; свіжий і вже поставлений — ні. Дзеркало `AlertNotificationSweepWorker`.
RSpec.describe EcosystemHealingSweepWorker, type: :worker do
  subject(:sweep) { described_class.new.perform }

  def enqueued_ids = EcosystemHealingWorker.jobs.map { |job| job["args"].first }

  def record_with(pending:, age:)
    record = create(:maintenance_record)
    record.update_columns(healing_pending: pending, updated_at: age.ago)
    EcosystemHealingWorker.jobs.clear # постановка з колбека самої фабрики — не предмет
    record
  end

  # Ретрай перекрився б із наступним проходом cron і прочитав ті самі мітки до їх зняття.
  it "does not retry — the next cron pass re-reads the same marks anyway" do
    expect(described_class.get_sidekiq_options["retry"]).to be(false)
  end

  it "enqueues the lost healing past the grace and clears its mark" do
    lost = record_with(pending: true, age: described_class::GRACE + 1.minute)

    sweep

    expect(enqueued_ids).to eq([ lost.id ])
    expect(lost.reload.healing_pending).to be(false)
  end

  it "leaves a record inside the grace — its after_commit may still be running" do
    record_with(pending: true, age: described_class::GRACE - 1.minute)

    sweep

    expect(enqueued_ids).to be_empty
  end

  it "does not re-enqueue a record whose healing was already enqueued" do
    record_with(pending: false, age: 1.hour)

    sweep

    expect(enqueued_ids).to be_empty
  end
end
