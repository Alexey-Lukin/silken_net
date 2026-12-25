# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [ARCH.59 · лік 3] Сторож загубленої постановки: активний алерт, чиє сповіщення не поставили
# (мітка лишилась), дістає постановку тим самим методом, що й колбек; свіжий, вирішений і вже
# поставлений — ні.
RSpec.describe AlertNotificationSweepWorker, type: :worker do
  subject(:sweep) { described_class.new.perform }

  def enqueued_ids = AlertNotificationWorker.jobs.map { |job| job["args"].first }

  # `marked` — коли рядок зберегли востаннє: мітку ставить саме це збереження.
  def alert_with(pending:, age:, marked: age, status: :active)
    alert = create(:ews_alert, :fire, status: status)
    alert.update_columns(notification_pending: pending, created_at: age.ago, updated_at: marked.ago)
    AlertNotificationWorker.jobs.clear # постановка з колбека самої фабрики — не предмет
    alert
  end

  # Ретрай перекрився б із наступним проходом cron і прочитав ті самі мітки до їх зняття — другий лист.
  it "does not retry — the next cron pass re-reads the same marks anyway" do
    expect(described_class.get_sidekiq_options["retry"]).to be(false)
  end

  it "enqueues the lost notification of an active alert past the grace and clears its mark" do
    lost = alert_with(pending: true, age: described_class::GRACE + 1.minute)

    sweep

    expect(enqueued_ids).to eq([ lost.id ])
    expect(lost.reload.notification_pending).to be(false)
  end

  it "leaves an alert inside the grace — its after_create_commit may still be running" do
    alert_with(pending: true, age: described_class::GRACE - 1.minute)

    sweep

    expect(enqueued_ids).to be_empty
  end

  # Про той самий рядок кажуть і вдруге — новий вогонь, повернена критична. Судити його за народженням означало б не лишити
  # запасу зовсім: прохід між комітом і постановкою слав би другий лист.
  it "leaves an old alert inside the grace as well once it has been marked anew" do
    alert_with(pending: true, age: 30.days, marked: 1.second)

    sweep

    expect(enqueued_ids).to be_empty
  end

  it "does not notify about an alert that is no longer active" do
    alert_with(pending: true, age: 1.hour, status: :resolved)

    sweep

    expect(enqueued_ids).to be_empty
  end

  it "does not re-enqueue an alert whose notification was already enqueued" do
    alert_with(pending: false, age: 1.hour)

    sweep

    expect(enqueued_ids).to be_empty
  end
end
